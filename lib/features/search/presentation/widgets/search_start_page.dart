import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/multimedia_card.dart';
import '../../data/recent_searches.dart';
import '../search_text_direction.dart';

/// Recent searches embedded above the catalogue in its scroll view.
class SearchStartPage extends StatefulWidget {
  const SearchStartPage({
    super.key,
    required this.recents,
    required this.onRecent,
    required this.onRemoveRecent,
    required this.onClearRecents,
    this.pinned = const [],
    this.onTogglePin,
    this.onRequestSearchFocus,
  });

  final List<String> recents;
  final List<String> pinned;
  final ValueChanged<String>? onTogglePin;
  final ValueChanged<String> onRecent;
  final ValueChanged<String> onRemoveRecent;
  final VoidCallback onClearRecents;
  final VoidCallback? onRequestSearchFocus;

  @override
  State<SearchStartPage> createState() => SearchStartPageState();
}

class SearchStartPageState extends State<SearchStartPage> {
  final _focus = <String, FocusNode>{};

  List<String> get _recents =>
      visibleRecentSearches(widget.recents, widget.pinned);

  FocusNode _nodeFor(String query) => _focus.putIfAbsent(query, FocusNode.new);

  /// Allows Down Arrow from the empty input to enter visible search history.
  bool focusFirstChip() {
    final recents = _recents;
    if (recents.isEmpty) return false;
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
    _revealHistoryControl(
      node.context,
      keepVisiblePosition: keepVisiblePosition,
    );
  }

  void _revealHistoryControl(
    BuildContext? nodeContext, {
    bool keepVisiblePosition = false,
  }) {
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
    if (identical(oldWidget.recents, widget.recents) &&
        identical(oldWidget.pinned, widget.pinned))
      return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final visible = _recents.toSet();
      final removed = _focus.keys
          .where((query) => !visible.contains(query))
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
      final current = _recents;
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

  void _togglePin(BuildContext control, String query, bool wasPinned) {
    widget.onTogglePin?.call(query);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !control.mounted) return;
      if (isRecentSearchPinned(widget.pinned, query) == wasPinned) return;
      // Pinning reorders the rail. Reveal the moved control without resetting
      // its focus, or scrolling when the pin limit leaves the list unchanged.
      _revealHistoryControl(control, keepVisiblePosition: true);
    });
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
    final hasUnpinned = widget.recents.any(
      (query) => !isRecentSearchPinned(widget.pinned, query),
    );
    final clear = hasUnpinned
        ? TextButton.icon(
            onPressed: widget.onClearRecents,
            style: TextButton.styleFrom(
              foregroundColor: theme.colorScheme.error,
            ),
            icon: const Icon(Icons.delete_outline, size: 16),
            label: Text(
              widget.pinned.isEmpty
                  ? appText(context, english: 'Clear all', arabic: 'مسح الكل')
                  : appText(
                      context,
                      english: 'Clear unpinned',
                      arabic: 'مسح غير المثبّت',
                    ),
            ),
          )
        : const SizedBox.shrink();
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

  Widget _recentChips(BuildContext context, List<String> recents) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final labelStyle = TextStyle(
      fontFamily: theme.textTheme.labelLarge?.fontFamily,
    );
    final background = colors.surfaceContainerHighest.withValues(alpha: 0.6);
    const shape = StadiumBorder();
    return LayoutBuilder(
      builder: (context, slot) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final recent in recents)
              Focus(
                key: ValueKey<String>('focus-recent-$recent'),
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: (_, event) => _handleKey(recent, event),
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: (slot.maxWidth - 8)
                          .clamp(0, double.infinity)
                          .toDouble(),
                    ),
                    child: Builder(
                      builder: (context) {
                        final pinned = isRecentSearchPinned(
                          widget.pinned,
                          recent,
                        );
                        final chip = InputChip(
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
                          deleteButtonTooltipMessage: appText(
                            context,
                            english: 'Remove “$recent” from recent searches',
                            arabic: 'إزالة «$recent» من عمليات البحث الأخيرة',
                          ),
                          onPressed: () => _useRecent(recent),
                          onDeleted: () => _removeRecent(recent),
                          deleteIcon: const Icon(Icons.close_rounded, size: 16),
                          side: BorderSide.none,
                          backgroundColor: pinned
                              ? colors.secondaryContainer
                              : background,
                          shape: shape,
                        );
                        if (widget.onTogglePin == null) return chip;
                        return Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(child: chip),
                            IconButton(
                              key: ValueKey<String>(
                                'search-recent-pin-$recent',
                              ),
                              iconSize: 18,
                              visualDensity: VisualDensity.standard,
                              color: colors.onSurfaceVariant,
                              isSelected: pinned,
                              icon: const Icon(Icons.push_pin_outlined),
                              selectedIcon: Icon(
                                Icons.push_pin_rounded,
                                color: colors.brightness == Brightness.light
                                    ? colors.onPrimaryFixedVariant
                                    : colors.primary,
                              ),
                              tooltip: appText(
                                context,
                                english: pinned
                                    ? 'Unpin “$recent”'
                                    : 'Pin “$recent”',
                                arabic: pinned
                                    ? 'إلغاء تثبيت «$recent»'
                                    : 'تثبيت «$recent»',
                              ),
                              onPressed: () =>
                                  _togglePin(context, recent, pinned),
                            ),
                          ],
                        );
                      },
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
    final recents = _recents;
    if (recents.isEmpty) return const SizedBox.shrink();
    final side = MultimediaCardLayout.catalogGridHorizontalPadding(context) + 4;
    return Column(
      key: const ValueKey<String>('search-recent-searches'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _recentsHeading(context, side),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: side),
          child: _recentChips(context, recents),
        ),
        const SizedBox(height: 16),
      ],
    );
  }
}
