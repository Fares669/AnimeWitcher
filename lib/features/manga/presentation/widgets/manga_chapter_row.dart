import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/utils/media_display_labels.dart';
import '../../../../core/utils/localized_text.dart';

import '../../../../core/domain/entity/manga.dart';
import '../../../../core/storage/manga_reading_repository.dart';
import '../../../../shared/widgets/card_flight.dart';
import '../../../../shared/widgets/touch_long_press_feedback.dart';

/// The merged repository value has identity equality, so an unchanged
/// cloud-confirmed chapter can be represented by a fresh object on every
/// reader revision. Compare the full immutable record, including its
/// non-rendered metadata, rather than retaining any stale account data.
final class MangaChapterRowReading {
  const MangaChapterRowReading(this.progress);

  final MangaReadingProgress? progress;

  Object? get _snapshot {
    final value = progress;
    return value == null
        ? null
        : (
            value.mangaId,
            value.chapterId,
            value.pageIndex,
            value.pageCount,
            value.updatedAt,
            value.isRead,
            value.isBookmarked,
          );
  }

  @override
  bool operator ==(Object other) =>
      other is MangaChapterRowReading && _snapshot == other._snapshot;

  @override
  int get hashCode => _snapshot.hashCode;
}

/// Details and downloaded chapters share the same mounted-row projection.
/// Repo replacement on account scope changes and explicit reading revisions
/// both refresh the same authority.
final mangaChapterRowReadingProvider = Provider.autoDispose
    .family<MangaChapterRowReading, (String, String)>((ref, identity) {
      ref.watch(mangaReadingRevisionProvider);
      final repository = ref.watch(mangaReadingRepositoryProvider);
      return MangaChapterRowReading(repository.get(identity.$1, identity.$2));
    });

class MangaChapterRow extends StatelessWidget {
  const MangaChapterRow({
    super.key,
    required this.chapter,
    this.progress,
    this.publishedLabel,
    this.action,
    this.onTap,
    this.focusNode,
    this.onLongPress,
    this.selected = false,
    this.selecting = false,
  });

  final MangaChapter chapter;
  final MangaReadingProgress? progress;
  final String? publishedLabel;
  final Widget? action;
  final VoidCallback? onTap;
  final FocusNode? focusNode;
  final bool Function()? onLongPress;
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

    final largeType = MediaQuery.textScalerOf(context).scale(16) > 22;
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
    final open = onTap;

    final surface = Directionality(
      textDirection: TextDirection.rtl,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        decoration: BoxDecoration(
          color: selected ? accent.withValues(alpha: 0.15) : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Semantics(
          selected: selecting || selected ? selected : null,
          child: TouchLongPressInkWell(
            focusNode: focusNode,
            borderRadius: BorderRadius.circular(10),
            onTap: selecting || open == null
                ? open
                : () => CardFlight.run(
                    context,
                    open,
                    identity: (chapter.mangaId, chapter.id),
                  ),
            onLongPress: onLongPress,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              child: Row(
                children: <Widget>[
                  // The name already carries the number, so the leading place
                  // is the book: a second number beside it read as a repeat.
                  Icon(
                    isRead
                        ? Icons.check_circle_outline_rounded
                        : Icons.menu_book_rounded,
                    color: foreground,
                    semanticLabel: isRead
                        ? appText(
                            context,
                            english: 'Read',
                            arabic: 'تمت قراءته',
                          )
                        : null,
                  ),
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
                                text: localizedChapterLabel(context, chapter),
                                style: TextStyle(color: foreground),
                              ),
                              if (label != null)
                                TextSpan(
                                  text: ' • $label',
                                  semanticsLabel: appText(
                                    context,
                                    english: ', Page $pagesRead of $pageCount',
                                    arabic: '، الصفحة $pagesRead من $pageCount',
                                  ),
                                  style: TextStyle(color: secondary),
                                ),
                            ],
                          ),
                          maxLines: largeType ? null : 1,
                          overflow: largeType
                              ? TextOverflow.clip
                              : TextOverflow.ellipsis,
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
                            child: Semantics(
                              // A progress-bar role requires a numeric value.
                              // Keep its paint, but announce this sentence as
                              // a plain label when the fraction is hidden.
                              excludeSemantics: true,
                              label: label == null
                                  ? appText(
                                      context,
                                      english: 'Page $pagesRead of $pageCount',
                                      arabic: 'الصفحة $pagesRead من $pageCount',
                                    )
                                  : null,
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
                        child: Center(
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
      ),
    );
    return CardFlightSource(child: surface);
  }
}
