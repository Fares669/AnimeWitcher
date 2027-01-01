import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'search_text_direction.dart';

/// App-level navigation around the Search query editor.
KeyEventResult handleSearchQueryKey(
  KeyEvent event, {
  required TextEditingValue value,
  required TextDirection fallbackDirection,
  required FocusNode clearButton,
  required VoidCallback onEscape,
  required bool Function() focusResults,
}) {
  if (event is! KeyDownEvent) return KeyEventResult.ignored;
  // Escape and the arrows belong to the editor/IME until its candidate is
  // committed. Only skip the screen's shortcuts; don't consume the event.
  if (value.isComposingRangeValid && !value.composing.isCollapsed) {
    return KeyEventResult.ignored;
  }
  final key = event.logicalKey;
  if (key == LogicalKeyboardKey.escape && value.text.isNotEmpty) {
    onEscape();
    return KeyEventResult.handled;
  }

  // Only an unmodified horizontal arrow at the end of the query can
  // cross into Clear. Ordinary typing, selection and caret motion do
  // not need to scan the query's Unicode direction.
  if (key == LogicalKeyboardKey.arrowLeft ||
      key == LogicalKeyboardKey.arrowRight) {
    final selection = value.selection;
    if (value.text.isNotEmpty &&
        selection.isCollapsed &&
        selection.extentOffset == value.text.length) {
      final keyboard = HardwareKeyboard.instance;
      if (!keyboard.isShiftPressed &&
          !keyboard.isControlPressed &&
          !keyboard.isAltPressed &&
          !keyboard.isMetaPressed) {
        final direction = searchTextDirection(
          value.text,
          fallback: fallbackDirection,
        );
        final endArrow = direction == TextDirection.rtl
            ? LogicalKeyboardKey.arrowLeft
            : LogicalKeyboardKey.arrowRight;
        if (key == endArrow &&
            clearButton.context != null &&
            clearButton.canRequestFocus) {
          clearButton.requestFocus();
          return KeyEventResult.handled;
        }
      }
    }
  }
  if (key == LogicalKeyboardKey.arrowDown && focusResults()) {
    return KeyEventResult.handled;
  }
  return KeyEventResult.ignored;
}
