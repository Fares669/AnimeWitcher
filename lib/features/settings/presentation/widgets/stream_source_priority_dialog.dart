import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/domain/stream_source_preferences.dart';
import '../general_settings_provider.dart';
import 'reorder_settings_dialog.dart';

Future<void> showStreamServerPriorityDialog(
  BuildContext context,
  WidgetRef ref,
  List<String> current,
) {
  final container = ProviderScope.containerOf(context, listen: false);
  return _showStreamPriorityDialog(
    context,
    title: 'أولوية السيرفرات',
    current: normalizeStreamPriority(current, defaultStreamServerPriority),
    onSave: (order) => container
        .read(generalSettingsProvider.notifier)
        .setStreamServerPriority(order),
  );
}

Future<void> showStreamQualityPriorityDialog(
  BuildContext context,
  WidgetRef ref,
  List<String> current,
) {
  final container = ProviderScope.containerOf(context, listen: false);
  return _showStreamPriorityDialog(
    context,
    title: 'أولوية الجودة',
    current: normalizeStreamPriority(current, defaultStreamQualityPriority),
    onSave: (order) => container
        .read(generalSettingsProvider.notifier)
        .setStreamQualityPriority(order),
  );
}

Future<void> _showStreamPriorityDialog(
  BuildContext context, {
  required String title,
  required List<String> current,
  required Future<void> Function(List<String>) onSave,
}) => showReorderSettingsDialog<String>(
  context: context,
  title: title,
  instructions:
      'اسحب العناصر أو اضغط على مقبضها لترتيب الأولوية من الأعلى إلى الأسفل.',
  initialOrder: current,
  label: (entry) => entry,
  itemKey: (entry) => ValueKey('stream-priority-$entry'),
  onSave: onSave,
  rowBuilder: (context, entry, move, _, _) =>
      ListTile(title: Text(entry), trailing: move),
);
