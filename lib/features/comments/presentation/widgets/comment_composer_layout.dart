import 'package:flutter/material.dart';

import '../../../../core/widgets/m3_toast_overlay.dart';

/// The native surface shared by open and closed discussion composers.
Widget buildCommentComposerFrame(
  BuildContext context, {
  required Widget child,
  EdgeInsetsGeometry padding = const EdgeInsets.fromLTRB(12, 8, 12, 8),
  double? width,
}) {
  final theme = Theme.of(context);
  return M3ToastBottomClearance(
    child: SafeArea(
      top: false,
      child: Container(
        width: width,
        padding: padding,
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          border: Border(top: BorderSide(color: theme.dividerColor)),
        ),
        child: child,
      ),
    ),
  );
}

/// A discussion editor and its native send control. The caller owns the
/// field, availability, draft, and optional action.
Row buildCommentComposerEditor({
  required Widget field,
  required String sendTooltip,
  required VoidCallback onSend,
  required bool publishing,
  double actionSpacing = 6,
  Widget? accessory,
}) => Row(
  crossAxisAlignment: CrossAxisAlignment.end,
  children: [
    Expanded(child: field),
    SizedBox(width: actionSpacing),
    ?accessory,
    IconButton.filled(
      tooltip: sendTooltip,
      onPressed: publishing ? null : onSend,
      icon: publishing
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.send_rounded),
    ),
  ],
);
