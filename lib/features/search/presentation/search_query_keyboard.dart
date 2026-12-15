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
  if (event.logicalKey == LogicalKeyboardKey.escape && value.text.isNotEmpty) {
    onEscape();
    return KeyEventResult.handled;
  }

  final direction = searchTextDirection(
    value.text,
    fallback: fallbackDirection,
  );
  final endArrow = direction == TextDirection.rtl
      ? LogicalKeyboardKey.arrowLeft
      : LogicalKeyboardKey.arrowRight;
  final keyboard = HardwareKeyboard.instance;
  final selection = value.selection;
  if (event.logicalKey == endArrow &&
      value.text.isNotEmpty &&
      selection.isCollapsed &&
      selection.extentOffset == value.text.length &&
      !keyboard.isShiftPressed &&
      !keyboard.isControlPressed &&
      !keyboard.isAltPressed &&
      !keyboard.isMetaPressed &&
      clearButton.context != null &&
      clearButton.canRequestFocus) {
    clearButton.requestFocus();
    return KeyEventResult.handled;
  }
  if (event.logicalKey == LogicalKeyboardKey.arrowDown && focusResults()) {
    return KeyEventResult.handled;
  }
  return KeyEventResult.ignored;
}
