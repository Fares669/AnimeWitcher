import 'package:flutter/material.dart';

import '../../../../core/account/animewitcher_comment_models.dart';
import '../../../../core/utils/avatar_image.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../core/utils/relative_time.dart';

/// Builds the shared author row for native comment and reply cards.
///
/// The caller owns any trailing actions, such as a comment's manage menu.
Widget buildAnimeWitcherCommentAuthorHeader(
  BuildContext context,
  AnimeWitcherComment entry, {
  required ThemeData theme,
  Widget? trailing,
}) {
  final colors = theme.colorScheme;
  final photo = entry.userPhotoUrl?.trim() ?? '';
  final english = appUsesEnglish(context);

  return Directionality(
    textDirection: english ? TextDirection.ltr : TextDirection.rtl,
    child: Row(
      children: [
        CircleAvatar(
          radius: 20,
          backgroundColor: colors.surfaceContainerHighest,
          backgroundImage: avatarImage(context, photo, radius: 20),
          child: photo.isEmpty
              ? Icon(Icons.person_rounded, color: colors.onSurfaceVariant)
              : null,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                entry.userName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                formatRelativeTime(entry.date, english: english),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        if (trailing != null) trailing,
      ],
    ),
  );
}
