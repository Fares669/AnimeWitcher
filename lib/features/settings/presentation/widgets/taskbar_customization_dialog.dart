import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/navigation/taskbar_destination.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../general_settings_provider.dart';
import 'reorder_settings_dialog.dart';

Future<void> showTaskbarCustomizationDialog(
  BuildContext context,
  WidgetRef ref,
  List<String> currentOrder,
  Set<String> currentHidden,
) {
  final l10n = AppLocalizations.of(context)!;
  final container = ProviderScope.containerOf(context, listen: false);
  final order = normalizeTaskbarOrder(currentOrder);
  final originalHidden = normalizeHiddenTaskbarItems(currentHidden);
  final hidden = originalHidden.toSet();
  // Match the visible navigation's legacy all-hidden fallback in the editor.
  if (hidden.length == order.length) hidden.remove(TaskbarDestination.home.id);

  return showReorderSettingsDialog<TaskbarDestination>(
    context: context,
    title: appText(
      context,
      english: 'Customize navigation',
      arabic: 'تخصيص شريط المهام',
    ),
    scrollHeadingInCompactLayout: true,
    instructions: appText(
      context,
      english: 'Drag a handle or use its menu. Keep at least one tab visible.',
      arabic: 'اسحب العناصر لتغيير ترتيبها، أو اضغط على مقبضها. اترك عنصرًا واحدًا ظاهرًا على الأقل.',
    ),
    initialOrder: order,
    label: (destination) => destination.label(l10n),
    itemKey: (destination) => ValueKey(destination.id),
    onSave: (order) => container
        .read(generalSettingsProvider.notifier)
        .setTaskbarPreferences(
          order.map((destination) => destination.id).toList(growable: false),
          Set<String>.unmodifiable(hidden),
        ),
    hasExtraChanges: () => !setEquals(originalHidden, hidden),
    rowBuilder: (context, destination, move, saving, edit) {
      final visible = !hidden.contains(destination.id);
      final isLastVisible = visible && hidden.length == order.length - 1;
      return Row(
        children: [
          Expanded(
            child: SwitchListTile(
              contentPadding: const EdgeInsetsDirectional.fromSTEB(10, 0, 4, 0),
              title: Text(destination.label(l10n)),
              subtitle: isLastVisible
                  ? Text(
                      appText(
                        context,
                        english: 'Last visible tab',
                        arabic: 'آخر عنصر ظاهر',
                      ),
                    )
                  : null,
              value: visible,
              onChanged: saving || isLastVisible
                  ? null
                  : (value) => edit(() {
                      if (value) {
                        hidden.remove(destination.id);
                      } else if (hidden.length < order.length - 1) {
                        // Another switch may have hidden the penultimate
                        // item since this row was built, before the next frame.
                        hidden.add(destination.id);
                      }
                    }),
            ),
          ),
          move,
        ],
      );
    },
  );
}
