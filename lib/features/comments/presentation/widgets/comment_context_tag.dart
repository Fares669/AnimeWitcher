import 'package:flutter/material.dart';

import '../../../../core/extensions/providers/animewitcher_manga_mapping.dart';
import '../../../../core/router/app_router.dart';

/// Compact work/episode/person labels shared by the comment lists.
class CommentContextTag extends StatelessWidget {
  const CommentContextTag(this.icon, this.label, {super.key, this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(10);
    return Semantics(
      button: onTap != null,
      label: label,
      child: Material(
        color: colors.primaryContainer,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 14, color: colors.onPrimaryContainer),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: colors.onPrimaryContainer,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class MangaCommentTag extends StatelessWidget {
  const MangaCommentTag({super.key, required this.id, this.name, this.onTap});

  final String id;
  final String? name;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final label = name ?? id;
    return CommentContextTag(
      Icons.menu_book_rounded,
      label,
      onTap:
          onTap ??
          () => MangaDetailsRoute(
            $extra: MangaDetailsRouteExtra(
              item: mapAnimeWitcherMangaHit({
                'manga_id': id,
                'manga_name': label,
              }),
            ),
          ).push<void>(context),
    );
  }
}
