import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../../shared/widgets/glass_dialog.dart';
import 'settings_dialog_route.dart';

typedef ReorderSettingsRow<T> = Widget Function(
  BuildContext context,
  T entry,
  Widget moveControl,
  bool saving,
  void Function(VoidCallback edit) change,
);

/// A staged ordering or visibility preference. No storage action is started
/// by drag, keyboard reorder, toggle, or closing a draft.
Future<void> showReorderSettingsDialog<T>({
  required BuildContext context,
  required String title,
  required String instructions,
  required List<T> initialOrder,
  required String Function(T) label,
  required Key Function(T) itemKey,
  required Future<void> Function(List<T>) onSave,
  required ReorderSettingsRow<T> rowBuilder,
  bool Function()? hasExtraChanges,
}) async {
  await showGlassDialog<void>(
    context: context,
    builder: (_) => _ReorderSettingsDialog<T>(
      title: title,
      instructions: instructions,
      initialOrder: initialOrder,
      label: label,
      itemKey: itemKey,
      onSave: onSave,
      rowBuilder: rowBuilder,
      hasExtraChanges: hasExtraChanges,
    ),
  );
}

class _ReorderSettingsDialog<T> extends StatefulWidget {
  const _ReorderSettingsDialog({
    required this.title,
    required this.instructions,
    required this.initialOrder,
    required this.label,
    required this.itemKey,
    required this.onSave,
    required this.rowBuilder,
    required this.hasExtraChanges,
  });

  final String title;
  final String instructions;
  final List<T> initialOrder;
  final String Function(T) label;
  final Key Function(T) itemKey;
  final Future<void> Function(List<T>) onSave;
  final ReorderSettingsRow<T> rowBuilder;
  final bool Function()? hasExtraChanges;

  @override
  State<_ReorderSettingsDialog<T>> createState() =>
      _ReorderSettingsDialogState<T>();
}

class _ReorderSettingsDialogState<T> extends State<_ReorderSettingsDialog<T>> {
  late final _order = List<T>.of(widget.initialOrder);
  bool _saving = false;
  bool _saveFailed = false;

  bool get _dirty =>
      !listEquals(_order, widget.initialOrder) ||
      (widget.hasExtraChanges?.call() ?? false);

  bool get _editable =>
      mounted && !_saving && ModalRoute.isCurrentOf(context) == true;

  void _edit(VoidCallback edit) {
    if (!_editable) return;
    setState(() {
      edit();
      _saveFailed = false;
    });
  }

  void _move(int from, int to) => _edit(() {
    if (from != to && to >= 0 && to < _order.length) {
      _order.insert(to, _order.removeAt(from));
    }
  });

  Future<void> _save() async {
    if (!_editable || !_dirty) return;
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context)!;
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    try {
      await widget.onSave(List<T>.unmodifiable(_order));
      if (mounted) finishSettingsDialog(navigator, route);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveFailed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final viewport = MediaQuery.sizeOf(context);
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
        title: Text(widget.title),
        content: SizedBox(
          width: (viewport.width - 64).clamp(240.0, 520.0),
          height: (viewport.height - 120).clamp(140.0, 560.0),
          child: ReorderableListView.builder(
            buildDefaultDragHandles: false,
            header: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                widget.instructions,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
            itemCount: _order.length,
            onReorderItem: _move,
            itemBuilder: (context, index) {
              final entry = _order[index];
              final move = ReorderableDragStartListener(
                index: index,
                enabled: !_saving,
                child: SizedBox.square(
                  dimension: kMinInteractiveDimension,
                  child: PopupMenuButton<int>(
                    enabled: !_saving && _order.length > 1,
                    tooltip: 'ترتيب ${widget.label(entry)}',
                    padding: EdgeInsets.zero,
                    onSelected: (step) {
                      final from = _order.indexOf(entry);
                      if (from >= 0) _move(from, from + step);
                    },
                    icon: const Icon(Icons.drag_handle_rounded),
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: -1,
                        enabled: index > 0,
                        child: const Text('نقل لأعلى'),
                      ),
                      PopupMenuItem(
                        value: 1,
                        enabled: index < _order.length - 1,
                        child: const Text('نقل لأسفل'),
                      ),
                    ],
                  ),
                ),
              );
              return Card(
                key: widget.itemKey(entry),
                margin: const EdgeInsets.only(bottom: 8),
                child: widget.rowBuilder(context, entry, move, _saving, _edit),
              );
            },
          ),
        ),
        actions: [
          if (_saveFailed)
            SizedBox(
              width: double.infinity,
              child: Semantics(
                liveRegion: true,
                child: Text(
                  'تعذّر الحفظ. جرّب مرة ثانية.',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ),
          TextButton(
            onPressed: _saving
                ? null
                : () {
                    if (_editable) Navigator.of(context).pop();
                  },
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: _saving || !_dirty ? null : _save,
            child: Text(_saving ? 'جارٍ الحفظ…' : 'حفظ'),
          ),
        ],
      ),
    );
  }
}
