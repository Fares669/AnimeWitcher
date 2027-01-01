import 'package:flutter/material.dart';

import '../../../../core/account/animewitcher_comment_models.dart';
import '../../../../core/account/animewitcher_sync_ids.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/router/app_router.dart';
import '../../../../core/utils/avatar_image.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../core/utils/relative_time.dart';
import '../../../../shared/widgets/animewitcher_profile_link.dart';
import '../animewitcher_replies_screen.dart';
import 'comment_context_tag.dart';

/// The same account activity card for self-management and another member's
/// public activity. The calling screen supplies its authorized action menu.
/// Public viewers opt in to reading spoilers; authors can read their own text.
class AnimeWitcherAccountActivityCard extends StatefulWidget {
  const AnimeWitcherAccountActivityCard({
    super.key,
    required this.comment,
    required this.isReviews,
    required this.menu,
    this.busy = false,
    this.hideSpoilers = false,
    this.onViewProfile,
  });

  final AnimeWitcherComment comment;
  final bool isReviews;
  final Widget menu;
  final bool busy;
  final bool hideSpoilers;

  /// Public activity opened from a profile can return to it rather than
  /// creating a second copy of the same route on every avatar tap.
  final VoidCallback? onViewProfile;

  @override
  State<AnimeWitcherAccountActivityCard> createState() =>
      _AnimeWitcherAccountActivityCardState();
}

class _AnimeWitcherAccountActivityCardState
    extends State<AnimeWitcherAccountActivityCard> {
  bool _revealed = false;

  @override
  void didUpdateWidget(covariant AnimeWitcherAccountActivityCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.comment.path != widget.comment.path ||
        oldWidget.comment.text != widget.comment.text ||
        oldWidget.comment.spoiler != widget.comment.spoiler) {
      _revealed = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final comment = widget.comment;
    final busy = widget.busy;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final photo = comment.userPhotoUrl?.trim() ?? '';
    final tags = _commentTags(comment);

    final card = Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          if (busy) const LinearProgressIndicator(minHeight: 2),
          IgnorePointer(
            ignoring: busy,
            child: Opacity(
              opacity: busy ? 0.58 : 1,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Directionality(
                      textDirection: appUsesEnglish(context)
                          ? TextDirection.ltr
                          : TextDirection.rtl,
                      child: Row(
                        children: [
                          AnimeWitcherProfileLink(
                            profileId: comment.userId,
                            onOpen: widget.onViewProfile,
                            child: CircleAvatar(
                              radius: 20,
                              backgroundColor: colors.surfaceContainerHighest,
                              backgroundImage: avatarImage(
                                context,
                                photo,
                                radius: 20,
                              ),
                              child: photo.isEmpty
                                  ? Icon(
                                      Icons.person_rounded,
                                      color: colors.onSurfaceVariant,
                                    )
                                  : null,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  comment.userName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  formatRelativeTime(
                                    comment.date,
                                    english: appUsesEnglish(context),
                                  ),
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          widget.menu,
                        ],
                      ),
                    ),
                    if (tags.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      // Work tags have a full accessible tap target around
                      // their painted pill, whereas episode tags are static.
                      // Align the actual pills, not their different top edges.
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: tags,
                      ),
                    ],
                    const SizedBox(height: 10),
                    if (widget.hideSpoilers && comment.spoiler && !_revealed)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton.icon(
                          onPressed: () => setState(() => _revealed = true),
                          icon: const Icon(Icons.visibility_outlined),
                          label: Text(appText(
                            context,
                            english: 'Reveal spoiler',
                            arabic: 'إظهار الحرق',
                          )),
                        ),
                      )
                    else
                      Directionality(
                        textDirection: TextDirection.rtl,
                        child: Text(
                          comment.text,
                          textAlign: TextAlign.start,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            height: 1.45,
                          ),
                        ),
                      ),
                    const SizedBox(height: 10),
                    if ((!widget.isReviews && comment.spoiler) ||
                        comment.repliesClosed ||
                        (widget.isReviews && !comment.published)) ...[
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          if (widget.isReviews && !comment.published)
                            _statusChip(
                              Icons.hourglass_top_rounded,
                              appText(
                                context,
                                english: 'Pending review',
                                arabic: 'جاري مراجعته',
                              ),
                              colors.tertiaryContainer,
                              colors.onTertiaryContainer,
                            ),
                          if (!widget.isReviews && comment.spoiler)
                            _statusChip(
                              Icons.local_fire_department_rounded,
                              appText(
                                context,
                                english: 'Spoilers',
                                arabic: 'حرق',
                              ),
                              colors.errorContainer,
                              colors.onErrorContainer,
                            ),
                          if (comment.repliesClosed)
                            _statusChip(
                              Icons.block_rounded,
                              appText(
                                context,
                                english: 'Replies off',
                                arabic: 'الردود متوقفة',
                              ),
                              colors.secondaryContainer,
                              colors.onSecondaryContainer,
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                    ],
                    Directionality(
                      textDirection: appUsesEnglish(context)
                          ? TextDirection.ltr
                          : TextDirection.rtl,
                      child: Row(
                        children: [
                          const Spacer(),
                          Icon(
                            Icons.favorite_border_rounded,
                            size: 18,
                            color: colors.onSurfaceVariant,
                          ),
                          const SizedBox(width: 4),
                          Text('${comment.likes}'),
                          const SizedBox(width: 14),
                          InkWell(
                            onTap: () => _openReplies(comment),
                            borderRadius: BorderRadius.circular(18),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 4,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.chat_bubble_outline_rounded,
                                    size: 18,
                                    color: colors.onSurfaceVariant,
                                  ),
                                  const SizedBox(width: 4),
                                  Text('${comment.replies}'),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
    // IgnorePointer blocks touch/mouse but not keyboard or remote actions.
    // Keep the text readable, and don't move focus back here after the save.
    return ExcludeFocus(excluding: busy, child: card);
  }

  List<Widget> _commentTags(AnimeWitcherComment comment) {
    final tags = <Widget>[];
    if (comment.animeId?.isNotEmpty == true) {
      tags.add(
        CommentContextTag(
          Icons.movie_outlined,
          comment.animeId!,
          onTap: () => _openAnime(comment),
        ),
      );
    } else if (comment.mangaId case final id?) {
      tags.add(MangaCommentTag(id: id, name: comment.mangaName));
    } else if (comment.characterName?.isNotEmpty == true) {
      tags.add(
        CommentContextTag(Icons.person_search_rounded, comment.characterName!),
      );
    }
    if (comment.episodeName?.isNotEmpty == true) {
      tags.add(
        CommentContextTag(
          Icons.play_circle_outline_rounded,
          comment.episodeName!,
        ),
      );
    }
    if (comment.newsId?.isNotEmpty == true) {
      tags.add(
        CommentContextTag(
          Icons.newspaper_rounded,
          appText(context, english: 'News', arabic: 'خبر'),
        ),
      );
    }
    return tags;
  }

  Widget _statusChip(
    IconData icon,
    String label,
    Color background,
    Color foreground,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: foreground),
          const SizedBox(width: 4),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall
                ?.copyWith(color: foreground, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }

  Future<void> _openReplies(AnimeWitcherComment comment) =>
      AnimeWitcherRepliesScreen.open(context, comment);

  void _openAnime(AnimeWitcherComment comment) {
    final animeId = comment.animeId?.trim();
    if (animeId == null || animeId.isEmpty) return;

    DetailsRoute(
      $extra: DetailsRouteExtra(
        item: MultimediaItem(
          title: animeId,
          url: AnimeWitcherSyncIds.mainUrl(animeId),
          posterUrl: '',
          contentType: MultimediaContentType.anime,
          provider: animeWitcherNativeProviderId,
        ),
      ),
    ).push<void>(context);
  }

}
