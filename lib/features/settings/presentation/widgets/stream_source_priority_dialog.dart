import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/domain/stream_source_preferences.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/glass_dialog.dart';
import '../general_settings_provider.dart';

Future<void> showStreamServerPriorityDialog(
  BuildContext context,
  WidgetRef ref,
  List<String> current,
) {
  return _showStreamPriorityDialog(
    context,
    title: appText(
      context,
      english: 'Server priority',
      arabic: 'أولوية السيرفرات',
    ),
    current: normalizeStreamPriority(current, defaultStreamServerPriority),
    onSave: (order) => ref
        .read(generalSettingsProvider.notifier)
        .setStreamServerPriority(order),
  );
}

Future<void> showStreamQualityPriorityDialog(
  BuildContext context,
  WidgetRef ref,
  List<String> current,
) {
  return _showStreamPriorityDialog(
    context,
    title: appText(
      context,
      english: 'Quality priority',
      arabic: 'أولوية الجودة',
    ),
    current: normalizeStreamPriority(current, defaultStreamQualityPriority),
    onSave: (order) => ref
        .read(generalSettingsProvider.notifier)
        .setStreamQualityPriority(order),
  );
}

Future<void> _showStreamPriorityDialog(
  BuildContext context, {
  required String title,
  required List<String> current,
  required Future<void> Function(List<String>) onSave,
}) async {
  final order = List<String>.of(current);

  await showGlassDialog<void>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setState) {
        final viewport = MediaQuery.sizeOf(context);
        return AlertDialog(
          surfaceTintColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 20,
            vertical: 16,
          ),
          contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          title: Text(title),
          content: SizedBox(
            width: (viewport.width - 64).clamp(240.0, 480.0).toDouble(),
            height: (viewport.height - 180).clamp(180.0, 460.0).toDouble(),
            child: ReorderableListView.builder(
              buildDefaultDragHandles: false,
              header: Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  'اسحب لترتيب الأولوية من الأعلى إلى الأسفل.',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
              itemCount: order.length,
              onReorderItem: (oldIndex, newIndex) => setState(
                () => order.insert(newIndex, order.removeAt(oldIndex)),
              ),
              itemBuilder: (context, index) => Card(
                key: ValueKey<String>('stream-priority-${order[index]}'),
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  title: Text(order[index]),
                  trailing: ReorderableDragStartListener(
                    index: index,
                    child: const SizedBox.square(
                      dimension: kMinInteractiveDimension,
                      // ReorderableDragStartListener defers hit testing to its
                      // child. A larger transparent margin alone is not a hit.
                      child: ColoredBox(
                        color: Colors.transparent,
                        child: Center(child: Icon(Icons.drag_handle_rounded)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () async {
                await onSave(order);
                if (dialogContext.mounted) Navigator.of(dialogContext).pop();
              },
              child: Text('حفظ'),
            ),
          ],
        );
      },
    ),
  );
}
