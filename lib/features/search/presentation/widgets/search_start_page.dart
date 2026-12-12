import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/multimedia_card.dart';
import '../search_text_direction.dart';

/// Recent searches embedded above the catalogue in its scroll view.
class SearchStartPage extends StatefulWidget {
  const SearchStartPage({
    super.key,
    required this.recents,
    required this.onRecent,
    required this.onRemoveRecent,
    required this.onClearRecents,
    this.onRequestSearchFocus,
  });

  final List<String> recents;
  final ValueChanged<String> onRecent;
  final ValueChanged<String> onRemoveRecent;
  final VoidCallback onClearRecents;
  final VoidCallback? onRequestSearchFocus;

  @override
  State<SearchStartPage> createState() => SearchStartPageState();
}

class SearchStartPageState extends State<SearchStartPage> {
  final _focus = <String, FocusNode>{};

  FocusNode _nodeFor(String query) => _focus.putIfAbsent(query, FocusNode.new);

  /// Allows Down Arrow from the empty input to enter visible search history.
  bool focusFirstChip() {
    final recents = widget.recents;
    if (widget.recents.isEmpty) return false;
    final node = _focus[recents.first];
    if (node == null || node.context == null || !node.canRequestFocus) {
      return false;
    }
    // A previous horizontal browse can leave the first chip mounted but
    // clipped. Move both focus and the history rail to that real chip.
    _revealChip(node);
    node.requestFocus();
    return true;
  }

  void _revealChip(FocusNode node, {bool keepVisiblePosition = false}) {
    final nodeContext = node.context;
    if (nodeContext == null || !nodeContext.mounted) return;
    final scroll = Scrollable.maybeOf(nodeContext, axis: Axis.horizontal);
    final target = nodeContext.findRenderObject();
    if (scroll == null || target == null || !target.attached) return;
    final position = scroll.position;
    if (!keepVisiblePosition) {
      position.ensureVisible(target);
      return;
    }
    // Reveal whichever edge was clipped without realigning a chip that
    // already fits. Flutter's position accounts for the direction of the rail.
    position.ensureVisible(
      target,
      alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
    );
    position.ensureVisible(
      target,
      alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    );
  }

  @override
  void didUpdateWidget(covariant SearchStartPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.recents, widget.recents)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final removed = _focus.keys
          .where((query) => !widget.recents.contains(query))
          .toList();
      for (final query in removed) {
        _focus.remove(query)?.dispose();
      }
    });
  }

  @override
  void dispose() {
    for (final node in _focus.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _removeRecent(String query) {
    // The chip's erase icon is a separate keyboard focus stop.
    if (_focus[query]?.hasFocus == true) {
      final current = widget.recents;
      final index = current.indexOf(query);
      if (current.length == 1) {
        widget.onRequestSearchFocus?.call();
      } else if (index >= 0) {
        final next = index == current.length - 1 ? index - 1 : index + 1;
        final replacement = _nodeFor(current[next]);
        replacement.requestFocus();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          // Wait for the removed chip to leave the rail; revealing the next
          // control against the old positions can scroll to the wrong place.
          if (mounted && replacement.hasPrimaryFocus) {
            _revealChip(replacement, keepVisiblePosition: true);
          }
        });
      }
    }
    widget.onRemoveRecent(query);
  }

  void _useRecent(String query) {
    final restoreFocus = _focus[query]?.hasPrimaryFocus == true;
    widget.onRecent(query);
    if (restoreFocus) widget.onRequestSearchFocus?.call();
  }

  KeyEventResult _handleKey(String recent, KeyEvent event) {
    if (event is! KeyDownEvent ||
        _focus[recent]?.hasPrimaryFocus != true ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed ||
        HardwareKeyboard.instance.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp &&
        widget.onRequestSearchFocus != null) {
      widget.onRequestSearchFocus?.call();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.delete) {
      _removeRecent(recent);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _recentsHeading(BuildContext context, double side) {
    final theme = Theme.of(context);
    final title = Text(
      appText(context, english: 'Recent', arabic: 'عمليات البحث الأخيرة'),
      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
    );
    final clear = TextButton.icon(
      onPressed: widget.onClearRecents,
      style: TextButton.styleFrom(foregroundColor: theme.colorScheme.error),
      icon: const Icon(Icons.delete_outline, size: 16),
      label: Text(appText(context, english: 'Clear all', arabic: 'مسح الكل')),
    );
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(side, 18, side - 8, 8),
      child: LayoutBuilder(
        builder: (context, slot) {
          // Keep the full title width at large accessibility sizes rather
          // than packing single words beside the destructive action.
          final em = MediaQuery.textScalerOf(context)
              .scale(theme.textTheme.titleMedium?.fontSize ?? 16);
          if (slot.maxWidth < em * 16) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                title,
                Align(alignment: AlignmentDirectional.centerEnd, child: clear),
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: title),
              clear,
            ],
          );
        },
      ),
    );
  }

  Widget _recentChips(BuildContext context) {
    final theme = Theme.of(context);
    final labelStyle = TextStyle(
      fontFamily: theme.textTheme.labelLarge?.fontFamily,
    );
    final background = theme.colorScheme.surfaceContainerHighest.withValues(
      alpha: 0.6,
    );
    const shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(99)),
    );
    return LayoutBuilder(
      builder: (context, slot) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final recent in widget.recents)
              Focus(
                key: ValueKey<String>('focus-recent-$recent'),
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: (_, event) => _handleKey(recent, event),
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: slot.maxWidth - 8 > 0 ? slot.maxWidth - 8 : 0,
                    ),
                    child: InputChip(
                      key: ValueKey<String>('search-recent-$recent'),
                      focusNode: _nodeFor(recent),
                      label: Text(
                        recent,
                        style: labelStyle,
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
                      onPressed: () => _useRecent(recent),
                      onDeleted: () => _removeRecent(recent),
                      deleteIcon: const Icon(Icons.close_rounded, size: 16),
                      side: BorderSide.none,
                      backgroundColor: background,
                      shape: shape,
                    ),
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
    if (widget.recents.isEmpty) return const SizedBox.shrink();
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
