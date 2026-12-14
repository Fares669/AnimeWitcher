import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/navigation/app_layout_style.dart';

/// One tab for [FilterStyleTabBar], matching search-filter icon+label tabs.
class FilterStyleTab extends StatelessWidget {
  const FilterStyleTab({
    super.key,
    required this.label,
    this.icon,
    this.leading,
    this.showDot = false,
    this.maxWidth,
    this.fitLabelHeight = false,
  });

  final String label;
  final IconData? icon;
  final Widget? leading;
  final bool showDot;

  /// When set, the label fills this width (equal-width [TabBar] tabs)
  /// and ellipsizes instead of overflowing.
  final double? maxWidth;

  /// Grow the tab only when an enlarged label needs more vertical room.
  final bool fitLabelHeight;

  static double _labelHeight(BuildContext context) {
    final style = DefaultTextStyle.of(context).style;
    final size = MediaQuery.textScalerOf(context).scale(style.fontSize ?? 14);
    // Keep the 46dp Material tab at normal sizes and leave room for the
    // complete scaled line, including the Arabic ascenders and descenders.
    return math.max(46.0, size * (style.height ?? 1.5) + 8);
  }

  @override
  Widget build(BuildContext context) {
    return Tab(
      height: fitLabelHeight ? _labelHeight(context) : null,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final cap =
              maxWidth ??
              (constraints.maxWidth.isFinite ? constraints.maxWidth : null);
          final labelText = Text(
            label,
            maxLines: 1,
            overflow: cap == null
                ? TextOverflow.visible
                : TextOverflow.ellipsis,
            textAlign: TextAlign.center,
          );
          final row = Row(
            mainAxisSize: maxWidth != null
                ? MainAxisSize.max
                : MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (leading != null || icon != null)
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    leading ?? Icon(icon, size: 20),
                    if (showDot)
                      const Positioned(
                        right: -3,
                        top: -3,
                        child: CircleAvatar(
                          radius: 4,
                          backgroundColor: Colors.redAccent,
                        ),
                      ),
                  ],
                ),
              if (leading != null || icon != null) const SizedBox(width: 7),
              if (cap == null) labelText else Flexible(child: labelText),
            ],
          );
          if (maxWidth != null) {
            return SizedBox(width: maxWidth, child: row);
          }
          if (cap == null) return row;
          return Align(
            alignment: Alignment.center,
            widthFactor: 1,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: cap),
              child: row,
            ),
          );
        },
      ),
    );
  }
}

/// Exact same chrome as the search-filter [TabBar]: gold label/underline
/// that slides smoothly with [TabController] / [TabBarView].
class FilterStyleTabBar extends StatelessWidget implements PreferredSizeWidget {
  const FilterStyleTabBar({
    super.key,
    required this.controller,
    required this.tabs,
    this.isScrollable = true,
    this.isolateFixedStrip = false,
    this.padding,
    this.labelPadding,
    this.indicatorSize,
    this.selectedColor,
    this.onTap,
  });

  final TabController controller;
  final List<Widget> tabs;
  final bool isScrollable;

  /// Opt in for a stretched strip of fixed-height text tabs. Custom,
  /// scrollable and content-sized tabs keep their intrinsic layout.
  final bool isolateFixedStrip;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? labelPadding;
  final TabBarIndicatorSize? indicatorSize;

  /// Overrides both the active label and underline for a local surface.
  final Color? selectedColor;
  final ValueChanged<int>? onTap;

  @override
  Size get preferredSize => const Size.fromHeight(46);

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final bar = TabBar(
      controller: controller,
      isScrollable: isScrollable,
      tabAlignment: !isScrollable
          ? TabAlignment.fill
          : appLayoutsAvailable(context)
          ? TabAlignment.center
          : TabAlignment.start,
      padding: padding,
      labelPadding: labelPadding,
      indicatorSize: indicatorSize,
      indicatorColor: selectedColor ?? colors.primary,
      labelColor: selectedColor ?? colors.primary,
      unselectedLabelColor: colors.onSurfaceVariant,
      onTap: onTap,
      tabs: tabs,
    );
    if (!isolateFixedStrip ||
        isScrollable ||
        tabs.isEmpty ||
        tabs.any(
          (tab) =>
              tab is! FilterStyleTab ||
              tab.fitLabelHeight ||
              tab.leading != null ||
              tab.icon != null,
        )) {
      return bar;
    }

    // Use the Material bar's own height (including its indicator) and
    // padding. Give animated labels a local build scope and paint boundary
    // so a swipe does not invalidate the surrounding responsive column.
    final insets =
        labelPadding ??
        TabBarTheme.of(context).labelPadding ??
        kTabLabelPadding;
    return SizedBox(
      height:
          bar.preferredSize.height + insets.vertical + (padding?.vertical ?? 0),
      child: RepaintBoundary(child: LayoutBuilder(builder: (_, _) => bar)),
    );
  }
}

/// Defers a [TabBarView] child until its tab is first reached, so pages that
/// fetch on mount keep [TabBarView]'s native indicator motion without every
/// tab requesting data as soon as the screen opens.
class LazyTabChild extends StatefulWidget {
  const LazyTabChild({
    super.key,
    required this.controller,
    required this.index,
    required this.builder,
    this.placeholder = const SizedBox.shrink(),
  });

  final TabController controller;
  final int index;
  final WidgetBuilder builder;
  final Widget placeholder;

  @override
  State<LazyTabChild> createState() => _LazyTabChildState();
}

class _LazyTabChildState extends State<LazyTabChild> {
  bool _visited = false;

  @override
  void initState() {
    super.initState();
    _visited = _isReached;
    if (!_visited) widget.controller.animation?.addListener(_handleAnimationTick);
  }

  @override
  void didUpdateWidget(covariant LazyTabChild oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_visited ||
        (identical(oldWidget.controller, widget.controller) &&
            oldWidget.index == widget.index)) {
      return;
    }
    oldWidget.controller.animation?.removeListener(_handleAnimationTick);
    _visited = _isReached;
    if (!_visited) widget.controller.animation?.addListener(_handleAnimationTick);
  }

  @override
  void dispose() {
    if (!_visited) widget.controller.animation?.removeListener(_handleAnimationTick);
    super.dispose();
  }

  // Build as soon as the view starts sliding toward this tab, so the incoming
  // page is not blank while the indicator animates.
  bool get _isReached {
    final value =
        widget.controller.animation?.value ??
        widget.controller.index.toDouble();
    return (value - widget.index).abs() < 0.999;
  }

  void _handleAnimationTick() {
    if (!_isReached) return;
    widget.controller.animation?.removeListener(_handleAnimationTick);
    setState(() => _visited = true);
  }

  @override
  Widget build(BuildContext context) {
    if (!_visited) return widget.placeholder;
    return widget.builder(context);
  }
}
