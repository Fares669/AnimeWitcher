import 'package:flutter/material.dart';

import '../../core/utils/localized_text.dart';
import '../../l10n/generated/app_localizations.dart';
import 'custom_widgets.dart' show buildBatchSelectionDockFrame;

bool useCompactBatchSelectionDock(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return size.width >= 520 && size.height < 450;
}

/// The Downloads-style selection actions, independent of anything they remove.
class BatchSelectionDock extends StatelessWidget {
  const BatchSelectionDock({
    super.key,
    required this.keyPrefix,
    required this.count,
    required this.allSelected,
    required this.compact,
    required this.onClear,
    required this.onSelectAll,
    required this.onDelete,
    this.selectAllTooltip,
    this.middleActions = const [],
  });

  final String keyPrefix;
  final int count;
  final bool allSelected;
  final bool compact;
  final VoidCallback? onClear;
  final VoidCallback? onSelectAll;
  final VoidCallback? onDelete;
  final String? selectAllTooltip;
  final List<Widget> middleActions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final delete = AppLocalizations.of(context)?.delete ?? 'حذف';
    final summary = Row(
      children: [
        if (!compact) ...[
          Icon(Icons.checklist_rounded, color: colors.primary, size: 22),
          const SizedBox(width: 10),
        ],
        Expanded(
          child: Semantics(
            container: true,
            liveRegion: true,
            child: Text(
              '$count ${appText(context, english: 'selected', arabic: 'محدد')}',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
              maxLines: compact ? 1 : null,
              overflow: compact ? TextOverflow.ellipsis : null,
            ),
          ),
        ),
        IconButton(
          key: ValueKey('$keyPrefix-clear-selection'),
          tooltip: appText(
            context,
            english: 'Clear selection',
            arabic: 'إلغاء التحديد',
          ),
          onPressed: onClear,
          icon: const Icon(Icons.close_rounded),
          constraints: compact
              ? const BoxConstraints(minWidth: 48, minHeight: 48)
              : null,
        ),
      ],
    );
    final commands = Row(
      children: [
        Expanded(
          child: FilledButton.icon(
            key: ValueKey('$keyPrefix-delete-selection'),
            style: FilledButton.styleFrom(
              backgroundColor: Colors.red.shade700,
              foregroundColor: Colors.white,
              disabledBackgroundColor: Colors.red.shade700,
              disabledForegroundColor: Colors.white70,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              minimumSize: const Size(0, 48),
            ),
            onPressed: onDelete,
            icon: const Icon(Icons.delete_outline_rounded, size: 19),
            label: FittedBox(fit: BoxFit.scaleDown, child: Text(delete)),
          ),
        ),
        ...middleActions,
        const SizedBox(width: 8),
        IconButton.filledTonal(
          key: ValueKey('$keyPrefix-select-all'),
          tooltip:
              selectAllTooltip ??
              (allSelected
                  ? appText(
                      context,
                      english: 'Deselect all',
                      arabic: 'إلغاء تحديد الكل',
                    )
                  : appText(
                      context,
                      english: 'Select all',
                      arabic: 'تحديد الكل',
                    )),
          onPressed: onSelectAll,
          icon: const Icon(Icons.select_all_rounded),
          style: IconButton.styleFrom(
            minimumSize: const Size(48, 48),
            maximumSize: const Size(48, 48),
          ),
        ),
      ],
    );
    return SafeArea(
      top: false,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: buildBatchSelectionDockFrame(
          colors: colors,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: compact
                ? Row(
                    children: [
                      SizedBox(width: 148, child: summary),
                      const SizedBox(width: 8),
                      Expanded(child: commands),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [summary, const SizedBox(height: 6), commands],
                  ),
          ),
        ),
      ),
    );
  }
}
