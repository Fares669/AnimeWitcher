import 'package:flutter/material.dart';

/// The same counter or toggle in the comments list and the replies thread.
class CommentReactionButton extends StatelessWidget {
  const CommentReactionButton({
    super.key,
    required this.icon,
    required this.count,
    required this.tooltip,
    required this.onTap,
    this.selected,
    this.busy = false,
  });

  final IconData icon;
  final int count;
  final String tooltip;
  final VoidCallback onTap;
  final bool? selected;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground = selected == true
        ? colors.primary
        : colors.onSurfaceVariant;
    final handleTap = busy ? null : onTap;
    return Semantics(
      container: true,
      button: true,
      toggled: selected,
      enabled: !busy,
      label: tooltip,
      value: '$count',
      onTap: handleTap,
      excludeSemantics: true,
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          onTap: handleTap,
          borderRadius: BorderRadius.circular(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: kMinInteractiveDimension,
              minHeight: kMinInteractiveDimension,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (busy)
                    SizedBox.square(
                      dimension: 17,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: foreground,
                      ),
                    )
                  else
                    Icon(icon, size: 19, color: foreground),
                  const SizedBox(width: 5),
                  Text(
                    '$count',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: foreground,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
