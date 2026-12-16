import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/account_providers.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/extensions/extension_manager.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../../shared/widgets/batch_selection_dock.dart';
import '../../../../shared/widgets/confirm_dialog.dart';
import '../../../../shared/widgets/multimedia_card.dart';
import '../library_bulk_removal.dart';

typedef LibrarySelectionRemove<Owner extends Object> =
    Future<LibraryBulkRemovalResult> Function(
      LibraryBulkRemoval bulk,
      Owner owner,
      List<MultimediaItem> items,
    );

/// View state for one rendered shelf. A null flag preserves a card's normal
/// navigation and appearance.
class LibrarySelectionControls {
  const LibrarySelectionControls._(this._selected, this.toggle);

  final Set<Object> _selected;
  final ValueChanged<MultimediaItem> toggle;

  bool get selecting => _selected.isNotEmpty;

  bool? stateFor(MultimediaItem item) =>
      selecting ? _selected.contains(multimediaCardFlightIdentity(item)) : null;
}

/// Keeps multi-selection (and confirmation) local to one list or history
/// pane. Search mixes lists, so it deliberately does not own one.
class LibrarySelectionPane<Owner extends Object>
    extends ConsumerStatefulWidget {
  const LibrarySelectionPane({
    super.key,
    required this.items,
    required this.scopeLabel,
    required this.captureOwner,
    required this.isCurrentOwner,
    required this.onRemove,
    required this.builder,
    this.isActive = true,
    this.hasUnloadedItems = false,
  });

  final Iterable<MultimediaItem> items;
  final String scopeLabel;
  final Owner Function(LibraryBulkRemoval bulk) captureOwner;
  final bool Function(LibraryBulkRemoval bulk, Owner owner) isCurrentOwner;
  final LibrarySelectionRemove<Owner> onRemove;
  final Widget Function(LibrarySelectionControls controls) builder;
  final bool isActive;
  final bool hasUnloadedItems;

  @override
  ConsumerState<LibrarySelectionPane<Owner>> createState() =>
      _LibrarySelectionPaneState<Owner>();
}

class _LibrarySelectionPaneState<Owner extends Object>
    extends ConsumerState<LibrarySelectionPane<Owner>> {
  final _dock = OverlayPortalController();
  final _focus = FocusNode(debugLabel: 'Library selection');
  final _ids = <Object>{};
  Owner? _owner;
  Iterable<MultimediaItem>? _indexedSource;
  Map<Object, MultimediaItem>? _indexedRows;
  bool _busy = false;
  bool _inTree = true;

  bool get _inForeground =>
      mounted &&
      _inTree &&
      widget.isActive &&
      (ModalRoute.of(context)?.isCurrent ?? true) &&
      TickerMode.valuesOf(context).enabled;

  // Index only while selecting, not when large read-only shelves open.
  Map<Object, MultimediaItem> _rows() {
    if (!identical(_indexedSource, widget.items)) {
      _indexedSource = widget.items;
      _indexedRows = {
        for (final item in widget.items)
          if (item.url.trim().isNotEmpty)
            multimediaCardFlightIdentity(item): item,
      };
    }
    return _indexedRows!;
  }

  void _forgetSelection() {
    _ids.clear();
    _owner = null;
    _indexedSource = null;
    _indexedRows = null;
  }

  void _cancel() {
    if (!_inForeground || _busy) return;
    setState(_forgetSelection);
    _dock.hide();
  }

  @override
  void didUpdateWidget(covariant LibrarySelectionPane<Owner> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.isActive) _forgetSelection();
  }

  @override
  void activate() {
    super.activate();
    _inTree = true;
  }

  @override
  void deactivate() {
    _inTree = false;
    super.deactivate();
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _toggle(MultimediaItem item) {
    if (_busy || !_inForeground) return;
    final bulk = ref.read(libraryBulkRemovalProvider);
    final owner = _owner ?? widget.captureOwner(bulk);
    final key = multimediaCardFlightIdentity(item);
    if (!widget.isCurrentOwner(bulk, owner) || !_rows().containsKey(key)) {
      return;
    }
    if (_ids.isEmpty) unawaited(HapticFeedback.mediumImpact());
    setState(() {
      _owner = owner;
      if (!_ids.add(key)) _ids.remove(key);
      if (_ids.isEmpty) _forgetSelection();
    });
    if (_ids.isEmpty) {
      _dock.hide();
    } else {
      if (!_dock.isShowing) _dock.show();
      if (!_focus.hasFocus) _focus.requestFocus();
    }
  }

  void _selectAll() {
    if (_busy || !_inForeground || _ids.isEmpty) return;
    final owner = _owner;
    if (owner == null ||
        !widget.isCurrentOwner(ref.read(libraryBulkRemovalProvider), owner)) {
      return;
    }
    // Never implicitly load or select unseen pages.
    setState(() => _ids.addAll(_rows().keys));
  }

  void _feedback(
    LibraryBulkRemovalResult result,
    List<MultimediaItem> targets,
    String scope,
  ) {
    final notices = ref.read(notificationServiceProvider);
    if (result.failed.isNotEmpty || result.stopped) {
      notices.showError(
        appText(
          context,
          english: 'Could not remove some titles from $scope. Try again.',
          arabic: 'تعذّر حذف بعض العناوين من $scope. حاول مجددًا.',
        ),
      );
    } else if (result.removed > 0) {
      final label = targets.length == 1
          ? targets.single.title
          : '${result.removed}';
      notices.showSuccess(
        appText(
          context,
          english: 'Removed $label from $scope',
          arabic: 'تم حذف $label من $scope',
        ),
      );
    } else if (result.skipped > 0) {
      notices.showError(
        appText(
          context,
          english: 'Those titles are no longer in $scope.',
          arabic: 'لم تعد هذه العناوين في $scope.',
        ),
      );
    }
  }

  Future<void> _confirmRemoval() async {
    if (_busy || !_inForeground || _ids.isEmpty) return;
    final scope = widget.scopeLabel;
    final bulk = ref.read(libraryBulkRemovalProvider);
    final owner = _owner;
    if (owner == null || !widget.isCurrentOwner(bulk, owner)) return;
    final rows = _rows();
    final ids = _ids.toSet();
    final targets = [
      for (final id in ids)
        if (rows[id] case final item?) item,
    ];
    if (targets.length != ids.length) return;
    final remove = widget.onRemove;
    final single = targets.length == 1;
    final l10n = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      final approved = await showConfirmDialog(
        context,
        title: appText(
          context,
          english: single ? 'Remove this title?' : 'Remove selected titles?',
          arabic: single ? 'حذف هذا العنوان؟' : 'حذف العناوين المحددة؟',
        ),
        subject: single
            ? targets.single.title
            : appText(
                context,
                english: 'Selected titles: ${targets.length}',
                arabic: 'عدد العناوين: ${targets.length}',
              ),
        message: appText(
          context,
          english: 'From “$scope” only.',
          arabic: 'من «$scope» فقط.',
        ),
        confirmLabel: l10n?.delete ?? 'حذف',
        cancelLabel: l10n?.cancel ?? 'إلغاء',
      );
      if (!approved ||
          !mounted ||
          !_inForeground ||
          !widget.isCurrentOwner(bulk, owner)) {
        return;
      }
      if (!identical(_owner, owner) ||
          _ids.length != ids.length ||
          !_ids.containsAll(ids) ||
          !ids.every(_rows().containsKey)) {
        ref
            .read(notificationServiceProvider)
            .showError(
              appText(
                context,
                english:
                    'This list changed. Review the selection and try again.',
                arabic: 'تغيّرت القائمة. راجع التحديد وحاول مجددًا.',
              ),
            );
        return;
      }
      final result = await remove(bulk, owner, targets);
      if (!mounted || !_inForeground || !widget.isCurrentOwner(bulk, owner)) {
        return;
      }
      setState(() {
        _ids.retainAll(result.failed.map(multimediaCardFlightIdentity));
        if (_ids.isEmpty) _forgetSelection();
      });
      if (_ids.isEmpty) _dock.hide();
      _feedback(result, targets, scope);
    } catch (_) {
      if (mounted && _inForeground && widget.isCurrentOwner(bulk, owner)) {
        ref
            .read(notificationServiceProvider)
            .showError(
              appText(
                context,
                english: 'Could not remove the selection. Try again.',
                arabic: 'تعذّر حذف العناصر المحددة. حاول مجددًا.',
              ),
            );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final owner = _owner;
    final revisions = ref.read(accountDataRevisionProvider.notifier);
    final revision = owner == null
        ? revisions.catalogRevision
        : ref.watch(
            accountDataRevisionProvider.select(
              (_) => revisions.catalogRevision,
            ),
          );
    final provider = owner == null
        ? ref.read(activeProviderProvider)?.packageName
        : ref.watch(
            activeProviderProvider.select((provider) => provider?.packageName),
          );
    // Drop an old session even when the new account has the exact same URLs.
    if (owner != null) {
      if (!widget.isCurrentOwner(ref.read(libraryBulkRemovalProvider), owner)) {
        _forgetSelection();
      } else {
        final rows = _rows();
        _ids.removeWhere((id) => !rows.containsKey(id));
        if (_ids.isEmpty) _forgetSelection();
      }
    }
    final count = _ids.length;
    final reserveDock = widget.isActive && count > 0;
    final showDock = reserveDock && _inForeground;
    final allSelected = count > 0 && count == _rows().length;
    final controls = LibrarySelectionControls._(_ids, (row) {
      if (revision ==
              ref.read(accountDataRevisionProvider.notifier).catalogRevision &&
          provider == ref.read(activeProviderProvider)?.packageName) {
        _toggle(row);
      }
    });
    return Focus(
      focusNode: _focus,
      skipTraversal: true,
      includeSemantics: false,
      onKeyEvent: (_, event) {
        if (showDock &&
            event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          _cancel();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: PopScope<Object?>(
        // Do not trap the route if an already confirmed operation is slow.
        canPop: !showDock || _busy,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && showDock) _cancel();
        },
        child: OverlayPortal(
          overlayLocation: OverlayChildLocation.rootOverlay,
          controller: _dock,
          overlayChildBuilder: (context) => !showDock
              ? const SizedBox.shrink()
              : Positioned(
                  left: 12,
                  right: 12,
                  bottom: 8,
                  child: MediaQuery.fromView(
                    view: View.of(context),
                    child: BatchSelectionDock(
                      key: const ValueKey('library-selection-bar'),
                      keyPrefix: 'library',
                      count: count,
                      allSelected: allSelected,
                      compact: useCompactBatchSelectionDock(context),
                      onClear: _busy ? null : _cancel,
                      onDelete: _busy ? null : _confirmRemoval,
                      onSelectAll: _busy
                          ? null
                          : allSelected
                          ? _cancel
                          : _selectAll,
                      selectAllTooltip: widget.hasUnloadedItems && !allSelected
                          ? appText(
                              context,
                              english: 'Select all shown titles',
                              arabic: 'تحديد كل العناوين المعروضة',
                            )
                          : null,
                    ),
                  ),
                ),
          // Retain the grid and its scroll/focus. The last row can scroll
          // clear of the dock; opening confirmation must not jump the grid.
          child: Padding(
            padding: EdgeInsets.only(
              bottom: reserveDock
                  ? useCompactBatchSelectionDock(context)
                        ? 100
                        : 148
                  : 0,
            ),
            child: widget.builder(controls),
          ),
        ),
      ),
    );
  }
}
