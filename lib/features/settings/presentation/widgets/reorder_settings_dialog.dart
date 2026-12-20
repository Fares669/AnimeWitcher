import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../../l10n/generated/app_localizations.dart';
import '../../../../shared/widgets/glass_dialog.dart';
import 'settings_dialog_route.dart';

typedef ReorderSettingsRow<T> = Widget Function(
  BuildContext context,
  T entry,
  Widget moveControl,
  bool saving,
  void Function(VoidCallback edit) change,
);

/// A native visibility toggle beside the existing reorder control.
Row buildReorderVisibilityRow({
  required String title,
  Widget? subtitle,
  required bool value,
  required ValueChanged<bool>? onChanged,
  required Widget moveControl,
}) => Row(
  children: [
    Expanded(
      child: SwitchListTile(
        contentPadding: const EdgeInsetsDirectional.fromSTEB(10, 0, 4, 0),
        title: Text(title),
        subtitle: subtitle,
        value: value,
        onChanged: onChanged,
      ),
    ),
    moveControl,
  ],
);

/// A staged ordering or visibility preference. No storage action is started
/// by drag, keyboard reorder, toggle, or closing a draft. If provided,
/// [restoreDefaultOrder] restores the order and any staged values only.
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
  List<T> Function()? restoreDefaultOrder,
  bool scrollHeadingInCompactLayout = false,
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
      restoreDefaultOrder: restoreDefaultOrder,
      scrollHeadingInCompactLayout: scrollHeadingInCompactLayout,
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
    required this.restoreDefaultOrder,
    required this.scrollHeadingInCompactLayout,
  });

  final String title;
  final String instructions;
  final List<T> initialOrder;
  final String Function(T) label;
  final Key Function(T) itemKey;
  final Future<void> Function(List<T>) onSave;
  final ReorderSettingsRow<T> rowBuilder;
  final bool Function()? hasExtraChanges;
  final List<T> Function()? restoreDefaultOrder;
  final bool scrollHeadingInCompactLayout;

  @override
  State<_ReorderSettingsDialog<T>> createState() =>
      _ReorderSettingsDialogState<T>();
}

class _ReorderSettingsDialogState<T> extends State<_ReorderSettingsDialog<T>> {
  late final _order = List<T>.of(widget.initialOrder);
  final _handles = <T, GlobalKey>{};
  bool _saving = false;
  bool _saveFailed = false;

  bool get _dirty =>
      !listEquals(_order, widget.initialOrder) ||
      (widget.hasExtraChanges?.call() ?? false);

  bool get _editable =>
      mounted &&
      !_saving &&
      TickerMode.valuesOf(context).enabled &&
      ModalRoute.isCurrentOf(context) == true;

  void _edit(VoidCallback edit) {
    if (!_editable) return;
    setState(() {
      edit();
      _saveFailed = false;
    });
  }

  void _move(int from, int to) => _edit(() {
    if (from != to &&
        from >= 0 &&
        from < _order.length &&
        to >= 0 &&
        to < _order.length) {
      _order.insert(to, _order.removeAt(from));
    }
  });

  // Moving by menu (rather than drag) can put the handle just beyond the
  // viewport. Reveal only the newly hidden edge so consecutive moves are easy.
  void _step(T entry, int step) {
    final from = _order.indexOf(entry);
    final to = from + step;
    if (!_editable || from < 0 || to < 0 || to >= _order.length) return;
    _move(from, to);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_editable || _order[to] != entry) return;
      final handle = _handles[entry]?.currentContext;
      if (handle == null) return;
      Scrollable.ensureVisible(
        handle,
        alignmentPolicy: step < 0
            ? ScrollPositionAlignmentPolicy.keepVisibleAtStart
            : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
    });
  }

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
    final compact =
        viewport.height - MediaQuery.viewInsetsOf(context).bottom < 380;
    // A tall pinned title can leave no viewport for the editable rows.
    // In short windows with very large text, let it scroll with the help.
    final scrollHeading =
        widget.scrollHeadingInCompactLayout &&
        compact &&
        MediaQuery.textScalerOf(context).scale(14) > 28;
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final english = l10n?.localeName == 'en';
    final saveLabel = l10n?.save ?? 'حفظ';
    final instructionText = Text(
      widget.instructions,
      style: theme.textTheme.bodyMedium,
    );
    final restore = widget.restoreDefaultOrder;
    final instructions = restore == null
        ? instructionText
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              instructionText,
              TextButton(
                onPressed: _saving
                    ? null
                    : () => _edit(() {
                        final defaults = restore();
                        _order
                          ..clear()
                          ..addAll(defaults);
                      }),
                child: Text(l10n?.resetToDefault ?? 'إعادة الضبط للافتراضي'),
              ),
            ],
          );
    final failure = _saveFailed
        ? Semantics(
            liveRegion: true,
            child: Text(
              english
                  ? 'Couldn’t save. Try again.'
                  : 'تعذّر الحفظ. جرّب مرة ثانية.',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          )
        : null;
    final cancel = TextButton(
      onPressed: _saving
          ? null
          : () {
              if (_editable) Navigator.of(context).pop();
            },
      child: Text(l10n?.cancel ?? 'إلغاء'),
    );
    final save = FilledButton(
      onPressed: _saving || !_dirty ? null : _save,
      child: Semantics(
        liveRegion: _saving,
        child: Text(
          _saving ? (english ? 'Saving…' : 'جارٍ الحفظ…') : saveLabel,
        ),
      ),
    );
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        contentPadding: compact
            ? const EdgeInsets.symmetric(horizontal: 12, vertical: 4)
            : const EdgeInsets.fromLTRB(12, 12, 12, 8),
        actionsPadding: compact
            ? const EdgeInsets.symmetric(horizontal: 12, vertical: 6)
            : null,
        semanticLabel: scrollHeading ? widget.title : null,
        title: scrollHeading ? null : Text(widget.title),
        content: SizedBox(
          width: (viewport.width - 64).clamp(240.0, 520.0),
          height: (viewport.height - 120).clamp(140.0, 560.0),
          child: ReorderableListView.builder(
            buildDefaultDragHandles: false,
            header: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: scrollHeading
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Semantics(
                          header: true,
                          child: Text(
                            widget.title,
                            style:
                                theme.dialogTheme.titleTextStyle ??
                                theme.textTheme.headlineSmall,
                          ),
                        ),
                        const SizedBox(height: 8),
                        instructions,
                      ],
                    )
                  : instructions,
            ),
            itemCount: _order.length,
            onReorderItem: _move,
            itemBuilder: (context, index) {
              final entry = _order[index];
              final label = widget.label(entry);
              final move = ReorderableDragStartListener(
                index: index,
                enabled: !_saving,
                child: SizedBox.square(
                  key: _handles.putIfAbsent(entry, GlobalKey.new),
                  dimension: kMinInteractiveDimension,
                  child: PopupMenuButton<int>(
                    enabled: !_saving && _order.length > 1,
                    tooltip: english ? 'Reorder $label' : 'ترتيب $label',
                    padding: EdgeInsets.zero,
                    onSelected: (step) => _step(entry, step),
                    icon: Semantics(
                      value: english
                          ? '${index + 1} of ${_order.length}'
                          : '${index + 1} من ${_order.length}',
                      child: const Icon(Icons.drag_handle_rounded),
                    ),
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: -1,
                        enabled: index > 0,
                        child: Text(english ? 'Move up' : 'نقل لأعلى'),
                      ),
                      PopupMenuItem(
                        value: 1,
                        enabled: index < _order.length - 1,
                        child: Text(english ? 'Move down' : 'نقل لأسفل'),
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
          if (compact && viewport.width >= 530 && failure != null)
            Row(
              children: [
                Expanded(child: failure),
                cancel,
                save,
              ],
            )
          else ...[
            if (failure != null)
              SizedBox(width: double.infinity, child: failure),
            cancel,
            save,
          ],
        ],
      ),
    );
  }
}
