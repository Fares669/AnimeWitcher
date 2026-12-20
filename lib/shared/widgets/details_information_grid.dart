import 'package:flutter/material.dart';

/// The responsive metadata grid shared by anime and manga details.
///
/// Only cell sizing depends on the layout callback. Keep the rendered
/// cell widgets when a resize supplies new constraints to the same grid.
Widget buildDetailsInformationGrid<T>({
  required Color surface,
  required Color outline,
  required List<T> entries,
  required Widget Function(T) buildCell,
}) {
  final cells = [for (final entry in entries) buildCell(entry)];
  return DecoratedBox(
    decoration: BoxDecoration(
      color: surface.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: outline.withValues(alpha: 0.38)),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Keep the compact two-column layout at normal sizes. A single
          // column gives longer Arabic labels and studio names enough room
          // when a phone is narrow or accessibility text is enlarged.
          final twoColumnWidth = (constraints.maxWidth - 20) / 2;
          final minimumCellWidth =
              108 * MediaQuery.textScalerOf(context).scale(14) / 14;
          final cellWidth = twoColumnWidth >= minimumCellWidth
              ? twoColumnWidth
              : constraints.maxWidth;
          return Wrap(
            spacing: 20,
            runSpacing: 22,
            children: <Widget>[
              for (final cell in cells) SizedBox(width: cellWidth, child: cell),
            ],
          );
        },
      ),
    ),
  );
}

/// Builds a metadata label with its original text or caller-owned action.
Widget buildDetailsInformationCell({
  required ThemeData theme,
  required String label,
  required Widget value,
}) => Column(
  crossAxisAlignment: CrossAxisAlignment.start,
  mainAxisSize: MainAxisSize.min,
  children: <Widget>[
    Text(
      label,
      style: theme.textTheme.titleSmall?.copyWith(
        color: theme.colorScheme.onSurface,
        fontWeight: FontWeight.w700,
      ),
    ),
    const SizedBox(height: 4),
    value,
  ],
);

/// Renders plain metadata in two lines, unless the caller keeps the whole value.
Widget buildDetailsInformationValue({
  required ThemeData theme,
  required String value,
  required bool wrapValue,
}) => Text(
  value,
  maxLines: wrapValue ? null : 2,
  overflow: wrapValue ? TextOverflow.visible : TextOverflow.ellipsis,
  style: theme.textTheme.bodyMedium?.copyWith(
    color: theme.colorScheme.onSurfaceVariant,
    height: 1.25,
  ),
);
