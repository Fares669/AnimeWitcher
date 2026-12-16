import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/domain/stream_source_preferences.dart';
import '../../../../core/utils/localized_text.dart';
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
    title: appText(
      context,
      english: 'Server priority',
      arabic: 'أولوية السيرفرات',
    ),
    label: (entry) => entry,
    current: normalizeStreamPriority(current, defaultStreamServerPriority),
    onSave: (order) => container
        .read(generalSettingsProvider.notifier)
        .setStreamServerPriority(order),
  );
}

/// Keep presentation labels separate from the stored source preference keys.
String streamQualityLabel(String entry, {required bool english}) =>
    entry == 'متعدد' && english ? 'Multiple qualities' : entry;

Future<void> showStreamQualityPriorityDialog(
  BuildContext context,
  WidgetRef ref,
  List<String> current,
) {
  final container = ProviderScope.containerOf(context, listen: false);
  final english = appUsesEnglish(context);
  return _showStreamPriorityDialog(
    context,
    title: appText(
      context,
      english: 'Quality priority',
      arabic: 'أولوية الجودة',
    ),
    label: (entry) => streamQualityLabel(entry, english: english),
    current: normalizeStreamPriority(current, defaultStreamQualityPriority),
    onSave: (order) => container
        .read(generalSettingsProvider.notifier)
        .setStreamQualityPriority(order),
  );
}

Future<void> _showStreamPriorityDialog(
  BuildContext context, {
  required String title,
  required String Function(String) label,
  required List<String> current,
  required Future<void> Function(List<String>) onSave,
}) => showReorderSettingsDialog<String>(
  context: context,
  title: title,
  instructions: appText(
    context,
    english: 'Drag or tap a handle. Highest priority first.',
    arabic: 'اسحب المقبض أو اضغط عليه. الأولوية للأعلى.',
  ),
  initialOrder: current,
  label: label,
  itemKey: (entry) => ValueKey('stream-priority-$entry'),
  onSave: onSave,
  rowBuilder: (context, entry, move, _, _) =>
      ListTile(title: Text(label(entry)), trailing: move),
);
