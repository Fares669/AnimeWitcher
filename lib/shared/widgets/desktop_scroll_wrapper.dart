import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/utils/responsive_breakpoints.dart';
import '../../core/providers/device_info_provider.dart';

class DesktopScrollWrapper extends ConsumerStatefulWidget {
  final Widget child;
  final ScrollController controller;
  final double scrollAmount;
  final Future<void> Function()? onScrollLeft;
  final Future<void> Function()? onScrollRight;

  /// Whether to show navigation buttons. If null, defaults to true on desktop platforms.
  final bool? showButtons;

  /// Whether to use compact styling (smaller buttons/padding).
  final bool isCompact;

  const DesktopScrollWrapper({
    super.key,
    required this.child,
    required this.controller,
    this.scrollAmount = 300.0,
    this.onScrollLeft,
    this.onScrollRight,
    this.showButtons,
    this.isCompact = false,
  });

  @override
  ConsumerState<DesktopScrollWrapper> createState() =>
      _DesktopScrollWrapperState();
}

class _DesktopScrollWrapperState extends ConsumerState<DesktopScrollWrapper> {
  bool _showLeft = false;
  bool _showRight = true;
  ScrollController? _arrowController;
  bool _arrowProbeScheduled = false;

  void _syncArrowTracking(bool showButtons) {
    final next = showButtons ? widget.controller : null;
    if (identical(_arrowController, next)) return;
    _arrowController?.removeListener(_updateArrows);
    _arrowController = next;
    if (next == null) return;

    // TV and touch rails do not need to sample arrow visibility on every
    // scroll update. Only subscribe while those controls are rendered.
    next.addListener(_updateArrows);
    final visibility = _arrowVisibility(next);
    if (visibility != null) {
      _showLeft = visibility.left;
      _showRight = visibility.right;
    }

    // Re-enabling controls or replacing the scrollable may change its
    // layout/scroll extents. Check once after it attaches, using the current
    // controller rather than capturing one that may already be obsolete.
    if (_arrowProbeScheduled) return;
    _arrowProbeScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _arrowProbeScheduled = false;
      _updateArrows();
    });
  }

  @override
  void dispose() {
    _arrowController?.removeListener(_updateArrows);
    _arrowController = null;
    super.dispose();
  }

  ({bool left, bool right})? _arrowVisibility(ScrollController controller) {
    // A replaced scrollable can briefly have no position (or both the old
    // and new position) until layout and disposal have finished.
    if (controller.positions.length != 1) return null;
    final position = controller.position;
    if (!position.hasPixels || !position.hasContentDimensions) return null;
    final canDecrease = position.pixels > position.minScrollExtent;
    final canIncrease = position.pixels < position.maxScrollExtent;
    final increasesTowardRight = position.axisDirection == AxisDirection.right;
    return (
      left: increasesTowardRight ? canDecrease : canIncrease,
      right: increasesTowardRight ? canIncrease : canDecrease,
    );
  }

  void _updateArrows() {
    final controller = _arrowController;
    if (!mounted || controller == null) return;
    final visibility = _arrowVisibility(controller);
    if (visibility == null) return;
    if (visibility.left != _showLeft || visibility.right != _showRight) {
      setState(() {
        _showLeft = visibility.left;
        _showRight = visibility.right;
      });
    }
  }

  void _scroll(bool right) {
    if (right && widget.onScrollRight != null) {
      widget.onScrollRight!();
      return;
    }
    if (!right && widget.onScrollLeft != null) {
      widget.onScrollLeft!();
      return;
    }

    if (!widget.controller.hasClients) return;

    final position = widget.controller.position;
    final increasesTowardRight = position.axisDirection == AxisDirection.right;
    final increaseOffset = right == increasesTowardRight;
    final current = widget.controller.offset;
    final target = current +
        (increaseOffset ? widget.scrollAmount : -widget.scrollAmount);

    widget.controller.animateTo(
      target.clamp(position.minScrollExtent, position.maxScrollExtent),
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  bool get _shouldShowButtons {
    // If running on a TV, always hide buttons (D-pad is used instead).
    // We use the profile provider for the most accurate detection.
    final profile = ref.watch(deviceProfileProvider).asData?.value;
    if (profile?.isTv == true) return false;

    // Fallback heuristic if provider is loading
    if (context.isTv) return false;

    // If explicitly set, use that value
    if (widget.showButtons != null) return widget.showButtons!;
    // Default: show on desktop platforms only. Uses the shared helper so it
    // also resolves correctly on web (dart:io Platform throws there).
    return ResponsiveBreakpoints.isDesktopPlatform();
  }

  @override
  Widget build(BuildContext context) {
    // Keep the offset listener aligned with the existing visibility policy.
    final showButtons = _shouldShowButtons;
    _syncArrowTracking(showButtons);
    if (!showButtons) return widget.child;

    return Stack(
      children: [
        NotificationListener<ScrollMetricsNotification>(
          onNotification: (notification) {
            // Content or viewport changes can expose a new scroll edge even
            // when the controller's pixel offset does not move.
            if (notification.depth == 0 &&
                notification.metrics.axis == Axis.horizontal) {
              _updateArrows();
            }
            return false;
          },
          child: widget.child,
        ),

        // Left Button
        if (_showLeft)
          Positioned.fill(
            child: Align(
              alignment: Alignment.centerLeft,
              child: _ScrollButton(
                icon: Icons.chevron_left,
                isCompact: widget.isCompact,
                onTap: () => _scroll(false),
              ),
            ),
          ),

        // Right Button
        if (_showRight)
          Positioned.fill(
            child: Align(
              alignment: Alignment.centerRight,
              child: _ScrollButton(
                icon: Icons.chevron_right,
                isCompact: widget.isCompact,
                onTap: () => _scroll(true),
              ),
            ),
          ),
      ],
    );
  }
}

class _ScrollButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  final bool isCompact;

  const _ScrollButton({
    required this.icon,
    required this.onTap,
    this.isCompact = false,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4.0),
      child: Material(
        color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.9),
        shape: const CircleBorder(),
        elevation: 4,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.all(isCompact ? 4.0 : 8.0),
            child: Icon(
              icon,
              color: Theme.of(context).colorScheme.onSurface,
              size: isCompact ? 20 : 24,
            ),
          ),
        ),
      ),
    );
  }
}
