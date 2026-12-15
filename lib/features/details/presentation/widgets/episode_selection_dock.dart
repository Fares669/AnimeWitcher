import 'package:flutter/material.dart';

import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/custom_widgets.dart';

class EpisodeSelectionDock extends StatelessWidget {
  const EpisodeSelectionDock({
    super.key,
    required this.selectedCount,
    required this.onClear,
    required this.onDownload,
    required this.onSetWatched,
    required this.onSelectAll,
  });

  final int selectedCount;
  final VoidCallback onClear;
  final VoidCallback onDownload;
  final ValueChanged<bool> onSetWatched;
  final VoidCallback onSelectAll;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final selectedLabel = appText(
      context,
      english: '$selectedCount selected',
      arabic: 'تم تحديد $selectedCount',
    );
    Widget actionButton({
      required String label,
      required IconData icon,
      required VoidCallback onPressed,
      required bool outlined,
    }) {
      final style = outlined
          ? OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
              visualDensity: VisualDensity.compact,
            )
          : FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
              visualDensity: VisualDensity.compact,
            );

      if (outlined) {
        return OutlinedButton.icon(
          onPressed: onPressed,
          icon: Icon(icon, size: 21),
          label: Text(label),
          style: style,
        );
      }

      return FilledButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 21),
        label: Text(label),
        style: style,
      );
    }

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
        child: buildBatchSelectionDockFrame(
          colors: colors,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 168),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.checklist_rounded,
                        color: colors.primary,
                        size: 22,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          selectedLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: appText(
                          context,
                          english: 'Clear selection',
                          arabic: 'إلغاء التحديد',
                        ),
                        visualDensity: VisualDensity.compact,
                        onPressed: onClear,
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(42),
                      ),
                      key: const ValueKey('batch-download-episodes'),
                      onPressed: onDownload,
                      icon: const Icon(Icons.download_rounded),
                      label: Text(
                        appText(
                          context,
                          english: 'Download $selectedCount',
                          arabic: 'تنزيل $selectedCount حلقة',
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: actionButton(
                          label: appText(
                            context,
                            english: 'Watched',
                            arabic: 'تمت مشاهدته',
                          ),
                          icon: Icons.visibility_rounded,
                          outlined: false,
                          onPressed: () => onSetWatched(true),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: actionButton(
                          label: appText(
                            context,
                            english: 'Unwatched',
                            arabic: 'غير مشاهدة',
                          ),
                          icon: Icons.visibility_off_rounded,
                          outlined: true,
                          onPressed: () => onSetWatched(false),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filledTonal(
                        tooltip: appText(
                          context,
                          english: 'Select all episodes',
                          arabic: 'تحديد جميع الحلقات',
                        ),
                        onPressed: onSelectAll,
                        icon: const Icon(Icons.select_all_rounded),
                        style: IconButton.styleFrom(
                          minimumSize: const Size(48, 48),
                          maximumSize: const Size(48, 48),
                        ),
                      ),
                    ],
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
