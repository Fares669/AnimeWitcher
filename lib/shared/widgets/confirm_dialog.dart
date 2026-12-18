import 'package:flutter/material.dart';

import '../../l10n/generated/app_localizations.dart';

/// The app's one confirmation dialog: a title, a message, a cancel
/// button and a confirm button — filled red when [destructive], a
/// plain filled button otherwise. Resolves true only when confirmed.
/// The Cancel action follows the locale unless [cancelLabel] is supplied.
/// Provide [subject] when the person needs to verify the exact item. In that
/// case the body can scroll at large text sizes while the actions stay usable.
Future<bool> showConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  String? subject,
  String? cancelLabel,
  bool destructive = true,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      final colors = Theme.of(dialogContext).colorScheme;
      return AlertDialog(
        title: Text(title),
        scrollable: subject != null,
        content: subject == null
            ? Text(message)
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    subject,
                    style: Theme.of(dialogContext).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  Text(message),
                ],
              ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(
              cancelLabel ??
                  AppLocalizations.of(dialogContext)?.cancel ??
                  'إلغاء',
            ),
          ),
          FilledButton(
            style: destructive
                ? FilledButton.styleFrom(
                    backgroundColor: colors.error,
                    foregroundColor: colors.onError,
                  )
                : null,
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(confirmLabel),
          ),
        ],
      );
    },
  );
  return confirmed == true;
}
