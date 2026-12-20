import 'package:flutter/material.dart';

import '../../../../core/utils/localized_text.dart';

/// Builds the native field shared by public comments, reviews, and replies.
/// The screen owns the draft, focus, and posting lifecycle.
TextField buildAnimeWitcherComposerField(
  BuildContext context, {
  required ColorScheme colors,
  required TextEditingController controller,
  required String hintText,
  FocusNode? focusNode,
  ValueChanged<String>? onChanged,
}) {
  const radius = BorderRadius.all(Radius.circular(20));
  const restingBorder = OutlineInputBorder(
    borderRadius: radius,
    borderSide: BorderSide.none,
  );
  return TextField(
    controller: controller,
    focusNode: focusNode,
    onChanged: onChanged,
    minLines: 1,
    maxLines: 4,
    maxLength: 500,
    textDirection: appUsesEnglish(context)
        ? TextDirection.ltr
        : TextDirection.rtl,
    decoration: InputDecoration(
      hintText: hintText,
      counterText: '',
      filled: true,
      fillColor: colors.surfaceContainerLow,
      border: restingBorder,
      enabledBorder: restingBorder,
      focusedBorder: OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: colors.primary, width: 1.5),
      ),
    ),
  );
}
