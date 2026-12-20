import 'package:flutter/material.dart';

import '../../../../core/utils/localized_text.dart';

import '../../../../core/domain/entity/multimedia_item.dart';

/// Alternate manga titles from the details response. Ratings live with the poster.
class MangaReferenceSection extends StatelessWidget {
  const MangaReferenceSection({super.key, required this.item});

  final MultimediaItem item;

  @override
  Widget build(BuildContext context) {
    final names = item.syncData?['awOtherNames']?.trim() ?? '';
    if (names.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Material(
        // ExpansionTile stores a bool. Give it its own slot instead of
        // sharing the surrounding details scroll view's double offset.
        key: PageStorageKey<String>('manga-other-names:${item.url}'),
        color: colors.surfaceContainerHighest.withValues(alpha: 0.55),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: colors.outlineVariant.withValues(alpha: 0.38),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          key: const ValueKey('manga-other-names'),
          initiallyExpanded: true,
          iconColor: colors.onSurfaceVariant,
          collapsedIconColor: colors.onSurfaceVariant,
          title: Text(
            appText(context, english: 'Other names', arabic: 'أسماء أخرى'),
            style: theme.textTheme.titleSmall?.copyWith(
              color: colors.onSurface,
              fontWeight: FontWeight.w700,
            ),
          ),
          shape: const Border(),
          collapsedShape: const Border(),
          expandedAlignment: AlignmentDirectional.centerStart,
          childrenPadding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 14),
          children: [
            SelectableText(
              names,
              // ExpansionTile stores a bool in the surrounding page bucket.
              // The selectable text must have a separate scroll offset.
              key: PageStorageKey<String>('manga-alternate-names:${item.url}'),
              style: theme.textTheme.bodyMedium?.copyWith(
                height: 1.65,
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
