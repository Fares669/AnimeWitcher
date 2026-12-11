import 'package:flutter/material.dart';

/// Shared chrome and hover state for the More and Library desktop sidebar rows.
abstract class DesktopSidebarRowState<T extends StatefulWidget>
    extends State<T> {
  bool _hovered = false;
  bool _focused = false;

  @protected
  Widget buildRow({
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
    required double verticalPadding,
    required Color accent,
    required Color onSurface,
    required Color onSurfaceVariant,
    required TextStyle? labelStyle,
    Widget? trailing,
    bool accessibleSizing = false,
  }) {
    final duration = accessibleSizing && MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 130);
    final wrapLabel =
        accessibleSizing && MediaQuery.textScalerOf(context).scale(14) >= 20;
    final background = selected
        ? accent.withValues(alpha: 0.13)
        : _hovered
        ? onSurface.withValues(alpha: 0.06)
        : const Color(0x00000000);
    final foreground = selected
        ? onSurface
        : _hovered
        ? onSurface.withValues(alpha: 0.9)
        : onSurfaceVariant;

    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Semantics(
          button: true,
          selected: selected,
          // A visible text label already joins this button's semantics.
          label: accessibleSizing ? null : label,
          child: InkWell(
            onTap: onTap,
            onFocusChange: (value) => setState(() => _focused = value),
            borderRadius: BorderRadius.circular(12),
            child: AnimatedContainer(
              duration: duration,
              curve: Curves.easeOut,
              constraints: accessibleSizing
                  ? const BoxConstraints(minHeight: kMinInteractiveDimension)
                  : null,
              decoration: BoxDecoration(
                color: background,
                borderRadius: BorderRadius.circular(12),
              ),
              padding: EdgeInsets.symmetric(
                horizontal: 10,
                vertical: verticalPadding,
              ),
              foregroundDecoration: _focused
                  ? BoxDecoration(
                      border: Border.all(color: accent, width: 2),
                      borderRadius: BorderRadius.circular(12),
                    )
                  : null,
              child: Row(
                children: [
                  // The mark of where you are, at the edge the language starts
                  // from. It holds its width when absent so the names below it
                  // do not shift as the selection moves.
                  AnimatedContainer(
                    duration: duration,
                    curve: Curves.easeOut,
                    width: 3,
                    height: selected ? 18 : 0,
                    decoration: BoxDecoration(
                      color: accent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Icon(icon, size: 20, color: selected ? accent : foreground),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: wrapLabel ? null : 1,
                      overflow: wrapLabel
                          ? TextOverflow.clip
                          : TextOverflow.ellipsis,
                      style: labelStyle?.copyWith(
                        color: foreground,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                  ?trailing,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
