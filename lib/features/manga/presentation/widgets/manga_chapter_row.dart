import 'package:flutter/material.dart';

import '../../../../core/domain/entity/manga.dart';
import '../../../../core/storage/manga_reading_repository.dart';

class MangaChapterRow extends StatelessWidget {
  const MangaChapterRow({
    super.key,
    required this.chapter,
    this.progress,
    this.publishedLabel,
    this.action,
    this.onTap,
    this.onLongPress,
    this.selected = false,
    this.selecting = false,
  });

  final MangaChapter chapter;
  final MangaReadingProgress? progress;
  final String? publishedLabel;
  final Widget? action;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool selected;
  final bool selecting;

  String? get progressLabel {
    final state = progress;
    if (state == null || state.isRead || state.pageCount <= 0) return null;
    return _progressLabel(state.pagesRead, state.pageCount);
  }

  // Reaching the last page hides the fraction even before this chapter is
  // marked read. The unmarked row still keeps its full progress indicator.
  static String? _progressLabel(int pages, int pageCount) =>
      pages > 0 && pages < pageCount ? '$pages/$pageCount' : null;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    final isRead = progress?.isRead == true;
    final accent = colors.primary;
    final foreground = colors.onSurface.withValues(alpha: isRead ? 0.52 : 1);
    final secondary = colors.onSurfaceVariant.withValues(
      alpha: isRead ? 0.45 : 0.72,
    );
    final state = progress;
    final pageCount = state?.pageCount ?? 0;
    final pagesRead = state == null || isRead || pageCount <= 0
        ? 0
        : state.pagesRead;
    final label = _progressLabel(pagesRead, pageCount);

    return Directionality(
      textDirection: TextDirection.rtl,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        decoration: BoxDecoration(
          color: selected ? accent.withValues(alpha: 0.15) : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Row(
              children: <Widget>[
                // The name already carries the number, so the leading place
                // is the book: a second number beside it read as a repeat.
                Icon(Icons.menu_book_rounded, color: foreground),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text.rich(
                        TextSpan(
                          children: <InlineSpan>[
                            TextSpan(
                              text: chapter.displayName,
                              style: TextStyle(color: foreground),
                            ),
                            if (label != null)
                              TextSpan(
                                text: ' • $label',
                                style: TextStyle(color: secondary),
                              ),
                          ],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: isRead
                              ? FontWeight.w500
                              : FontWeight.w600,
                        ),
                      ),
                      if (publishedLabel != null) ...<Widget>[
                        const SizedBox(height: 3),
                        Text(
                          publishedLabel!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: secondary,
                          ),
                        ),
                      ],
                      if (pagesRead > 0) ...<Widget>[
                        const SizedBox(height: 6),
                        SizedBox(
                          width: 140,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(2),
                            child: LinearProgressIndicator(
                              key: const ValueKey<String>(
                                'manga-chapter-current-progress',
                              ),
                              value: pagesRead / pageCount,
                              minHeight: 3,
                              color: accent,
                              backgroundColor: colors.onSurface.withValues(
                                alpha: 0.12,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (action != null || selecting || selected) ...<Widget>[
                  const SizedBox(width: 10),
                  if (selecting || selected)
                    SizedBox.square(
                      dimension: 34,
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: onTap,
                        child: Icon(
                          selected
                              ? Icons.check_circle_rounded
                              : Icons.radio_button_unchecked_rounded,
                          color: accent,
                        ),
                      ),
                    )
                  else
                    action!,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
