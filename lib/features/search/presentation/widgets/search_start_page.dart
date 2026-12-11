import 'package:flutter/material.dart';

import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/multimedia_card.dart';
import '../search_text_direction.dart';

/// Recent searches embedded above the catalogue in its scroll view.
class SearchStartPage extends StatelessWidget {
  const SearchStartPage({
    super.key,
    required this.recents,
    required this.onRecent,
    required this.onRemoveRecent,
    required this.onClearRecents,
  });

  final List<String> recents;
  final ValueChanged<String> onRecent;
  final ValueChanged<String> onRemoveRecent;
  final VoidCallback onClearRecents;

  Widget _recentsHeading(BuildContext context, double side) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(side, 18, side - 8, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              appText(
                context,
                english: 'Recent',
                arabic: 'عمليات البحث الأخيرة',
              ),
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          TextButton.icon(
            onPressed: onClearRecents,
            style: TextButton.styleFrom(
              foregroundColor: theme.colorScheme.error,
            ),
            icon: const Icon(Icons.delete_outline, size: 16),
            label: Text(
              appText(context, english: 'Clear all', arabic: 'مسح الكل'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _recentChips(BuildContext context) {
    final background = Theme.of(context).colorScheme.surfaceContainerHighest
        .withValues(alpha: 0.6);
    const shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(99)),
    );
    return LayoutBuilder(
      builder: (context, slot) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final recent in recents)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 8),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: slot.maxWidth - 8 > 0 ? slot.maxWidth - 8 : 0,
                  ),
                  child: InputChip(
                    key: ValueKey<String>('search-recent-$recent'),
                    label: Text(
                      recent,
                      textDirection: searchTextDirection(
                        recent,
                        fallback: Directionality.of(context),
                      ),
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                    ),
                    deleteButtonTooltipMessage:
                        'إزالة «$recent» من عمليات البحث الأخيرة',
                    onPressed: () => onRecent(recent),
                    onDeleted: () => onRemoveRecent(recent),
                    deleteIcon: const Icon(Icons.close_rounded, size: 16),
                    side: BorderSide.none,
                    backgroundColor: background,
                    shape: shape,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (recents.isEmpty) return const SizedBox.shrink();
    final side = MultimediaCardLayout.catalogGridHorizontalPadding(context) + 4;
    return Column(
      key: const ValueKey<String>('search-recent-searches'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _recentsHeading(context, side),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: side),
          child: _recentChips(context),
        ),
        const SizedBox(height: 16),
      ],
    );
  }
}
