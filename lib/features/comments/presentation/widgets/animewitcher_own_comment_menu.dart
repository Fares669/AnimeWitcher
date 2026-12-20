import 'package:flutter/material.dart';

import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/confirm_dialog.dart';

enum AnimeWitcherOwnCommentMenuAction { edit, delete, closeReplies }

/// The native management menu for a viewer's own comment or review.
PopupMenuButton<AnimeWitcherOwnCommentMenuAction>
buildAnimeWitcherOwnCommentMenu(
  BuildContext context, {
  required bool repliesClosed,
  required ValueChanged<AnimeWitcherOwnCommentMenuAction> onSelected,
}) => PopupMenuButton<AnimeWitcherOwnCommentMenuAction>(
  tooltip: appText(context, english: 'Manage comment', arabic: 'إدارة التعليق'),
  onSelected: onSelected,
  itemBuilder: (context) => [
    PopupMenuItem<AnimeWitcherOwnCommentMenuAction>(
      value: AnimeWitcherOwnCommentMenuAction.edit,
      child: _actionRow(
        Icons.edit_rounded,
        appText(context, english: 'Edit', arabic: 'تعديل'),
      ),
    ),
    PopupMenuItem<AnimeWitcherOwnCommentMenuAction>(
      value: AnimeWitcherOwnCommentMenuAction.delete,
      child: _actionRow(
        Icons.delete_outline_rounded,
        appText(context, english: 'Delete', arabic: 'حذف'),
      ),
    ),
    PopupMenuItem<AnimeWitcherOwnCommentMenuAction>(
      value: AnimeWitcherOwnCommentMenuAction.closeReplies,
      enabled: !repliesClosed,
      child: _actionRow(
        Icons.block_rounded,
        repliesClosed
            ? appText(context, english: 'Replies off', arabic: 'الردود متوقفة')
            : appText(
                context,
                english: 'Turn off replies',
                arabic: 'منع الردود',
              ),
      ),
    ),
  ],
);

Widget _actionRow(IconData icon, String label) => Row(
  children: [Icon(icon, size: 20), const SizedBox(width: 10), Text(label)],
);

Future<bool> confirmAnimeWitcherOwnCommentDeletion(BuildContext context) =>
    showConfirmDialog(
      context,
      title: appText(
        context,
        english: 'Delete comment?',
        arabic: 'حذف التعليق؟',
      ),
      message: appText(
        context,
        english: 'This cannot be undone.',
        arabic: 'لا يمكن التراجع عن حذف التعليق.',
      ),
      cancelLabel: appText(context, english: 'Cancel', arabic: 'إلغاء'),
      confirmLabel: appText(context, english: 'Delete', arabic: 'حذف'),
    );

Future<bool> confirmAnimeWitcherOwnCommentRepliesOff(BuildContext context) =>
    showConfirmDialog(
      context,
      title: appText(
        context,
        english: 'Turn off replies?',
        arabic: 'منع الردود؟',
      ),
      message: appText(
        context,
        english: 'This comment will no longer accept new replies.',
        arabic: 'لن يقبل هذا التعليق ردودًا جديدة.',
      ),
      cancelLabel: appText(context, english: 'Cancel', arabic: 'إلغاء'),
      confirmLabel: appText(context, english: 'Turn off', arabic: 'منع'),
      destructive: false,
    );
