// Adapted from Mangayomi's ChapterTransitionPage (Apache-2.0).
// See docs/third_party/MANGAYOMI_READER_NOTICE.md.
import 'package:flutter/material.dart';

import '../../../../core/services/notification_service.dart';
import '../../../../core/widgets/m3_feedback_pill.dart';

import '../../../../core/utils/media_display_labels.dart';
import '../../../../core/utils/localized_text.dart';

import '../../../../core/domain/entity/manga.dart';
import '../manga_reader_settings.dart';

bool mangaReaderShouldAdvancePastTransition({
  required double extentAfter,
  required double overscroll,
}) => extentAfter <= 0.5 && overscroll > 0;

enum MangaReaderChapterHandoffState { ready, loading, failed }

// Keep chapter separators compact at ordinary type sizes. Readers using
// large system type can scroll to see the full name, including its ending.
bool _capChapterDividerName(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(16) < 24;

/// A short handoff inside the scrolling reader; advancing by scrolling does
/// not require this button. If offered, the same action works by tap or key.
class MangaReaderChapterDivider extends StatelessWidget {
  const MangaReaderChapterDivider({
    super.key,
    required this.currentChapter,
    required this.nextChapter,
    required this.mangaName,
    this.onContinue,
    this.handoff = MangaReaderChapterHandoffState.ready,
  });
  final MangaChapter currentChapter;
  final MangaChapter? nextChapter;
  final String mangaName;
  final VoidCallback? onContinue;
  final MangaReaderChapterHandoffState handoff;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final capName = _capChapterDividerName(context);
    return ColoredBox(
      color: theme.scaffoldBackgroundColor,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    const Expanded(child: Divider()),
                    Flexible(
                      flex: 4,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Text(
                          appText(
                            context,
                            english: 'Chapter finished',
                            arabic: 'تم إكمال الفصل',
                          ),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                    const Expanded(child: Divider()),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  localizedChapterLabel(context, currentChapter),
                  maxLines: capName ? 2 : null,
                  overflow: capName ? TextOverflow.ellipsis : TextOverflow.clip,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Icon(
                  nextChapter == null
                      ? Icons.check_circle_outline
                      : Icons.keyboard_arrow_down,
                  size: 20,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(height: 6),
                if (nextChapter case final next?)
                  if (handoff == MangaReaderChapterHandoffState.ready &&
                      onContinue == null)
                    _ChapterCard(chapter: next, primary: true, compact: true)
                  else
                    _ChapterHandoffCard(
                      key: ValueKey((
                        currentChapter.mangaId,
                        currentChapter.id,
                        next.id,
                      )),
                      chapter: next,
                      handoff: handoff,
                      onContinue: onContinue,
                    )
                else
                  Text(
                    appText(
                      context,
                      english:
                          'There’s no next chapter. You’ve finished $mangaName.',
                      arabic: 'لا يوجد فصل تالٍ — أنهيت قراءة $mangaName',
                    ),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ChapterHandoffCard extends StatefulWidget {
  const _ChapterHandoffCard({
    super.key,
    required this.chapter,
    required this.handoff,
    required this.onContinue,
  });

  final MangaChapter chapter;
  final MangaReaderChapterHandoffState handoff;
  final VoidCallback? onContinue;

  @override
  State<_ChapterHandoffCard> createState() => _ChapterHandoffCardState();
}

class _ChapterHandoffCardState extends State<_ChapterHandoffCard> {
  FocusNode? _actionFocus;

  @override
  void dispose() {
    _actionFocus?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final chapter = widget.chapter;
    if (widget.handoff == MangaReaderChapterHandoffState.loading) {
      final status = Semantics(
        container: true,
        liveRegion: true,
        label: appText(
          context,
          english:
              'Loading the next chapter: ${localizedChapterLabel(context, chapter)}',
          arabic:
              'جارٍ تحميل الفصل التالي: ${localizedChapterLabel(context, chapter)}',
        ),
        child: ExcludeSemantics(
          child: _ChapterCard(
            chapter: chapter,
            primary: true,
            compact: true,
            title: appText(
              context,
              english: 'Loading the next chapter',
              arabic: 'جارٍ تحميل الفصل التالي',
            ),
          ),
        ),
      );
      final focus = _actionFocus;
      if (focus == null) return status;
      // Keep the existing action's keyboard focus while it is pending. The
      // status is not an action or a tab stop, and never takes focus back.
      return Focus(
        focusNode: focus,
        skipTraversal: true,
        includeSemantics: false,
        child: status,
      );
    }
    final onContinue = widget.onContinue;
    final focus = onContinue == null
        ? null
        : _actionFocus ??= FocusNode(debugLabel: 'Reader next chapter');
    // InkWell uses the external node's traversal flag from the pending state.
    focus?.skipTraversal = false;
    final failed = widget.handoff == MangaReaderChapterHandoffState.failed;
    return _ChapterCard(
      chapter: chapter,
      primary: true,
      compact: true,
      onContinue: onContinue,
      focusNode: focus,
      isFailure: failed,
      title: failed
          ? appText(
              context,
              english: 'Could not load. Retry',
              arabic: 'تعذر التحميل. إعادة المحاولة',
            )
          : null,
      actionLabel: failed
          ? appText(
              context,
              english:
                  'Retry loading the next chapter: ${localizedChapterLabel(context, chapter)}',
              arabic:
                  'إعادة محاولة تحميل الفصل التالي: ${localizedChapterLabel(context, chapter)}',
            )
          : null,
    );
  }
}

class MangaReaderChapterTransitionPage extends StatelessWidget {
  const MangaReaderChapterTransitionPage({
    super.key,
    required this.currentChapter,
    required this.nextChapter,
    required this.mangaName,
    required this.readerMode,
    this.onContinue,
  });
  final MangaChapter currentChapter;
  final MangaChapter? nextChapter;
  final String mangaName;
  final MangaReaderMode readerMode;
  final VoidCallback? onContinue;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ColoredBox(
      color: theme.scaffoldBackgroundColor,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
          final stacked =
              readerMode.isVertical ||
              constraints.maxWidth < 400 * scale.clamp(1.0, 2.0);
          final current = _ChapterCard(chapter: currentChapter, primary: false);
          final next = nextChapter == null
              ? _endCard(context)
              : _ChapterCard(
                  chapter: nextChapter!,
                  primary: true,
                  onContinue: onContinue,
                  title: readerMode.isVertical && onContinue != null
                      ? appText(
                          context,
                          english: 'Continue to next chapter',
                          arabic: 'متابعة إلى الفصل التالي',
                        )
                      : null,
                );
          final arrow = Icon(
            nextChapter == null
                ? Icons.check_circle_outline
                : stacked
                ? Icons.keyboard_arrow_down
                : readerMode.isRtl
                ? Icons.keyboard_arrow_left
                : Icons.keyboard_arrow_right,
            size: stacked ? 28 : 36,
            color: theme.colorScheme.onSurfaceVariant,
          );
          return Center(
            child: SingleChildScrollView(
              primary: false,
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: stacked ? 432 : 600),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.auto_stories_outlined,
                      size: 40,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(height: 16),
                    Semantics(
                      header: true,
                      child: Text(
                        appText(
                          context,
                          english: 'End of chapter',
                          arabic: 'نهاية الفصل',
                        ),
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    if (stacked)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          current,
                          const SizedBox(height: 8),
                          arrow,
                          const SizedBox(height: 8),
                          next,
                        ],
                      )
                    else
                      Row(
                        textDirection: readerMode.isRtl
                            ? TextDirection.rtl
                            : TextDirection.ltr,
                        children: [
                          Expanded(child: current),
                          const SizedBox(width: 12),
                          arrow,
                          const SizedBox(width: 12),
                          Expanded(child: next),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _endCard(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.last_page, size: 24),
        const SizedBox(height: 6),
        Text(
          appText(
            context,
            english: 'No next chapter',
            arabic: 'لا يوجد فصل تالٍ',
          ),
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleMedium
              ?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        Text(
          appText(
            context,
            english: 'You’ve finished $mangaName',
            arabic: 'أنهيت قراءة $mangaName',
          ),
          textAlign: TextAlign.center,
        ),
      ],
    ),
  );
}

class _ChapterCard extends StatelessWidget {
  const _ChapterCard({
    required this.chapter,
    required this.primary,
    this.compact = false,
    this.onContinue,
    this.title,
    this.actionLabel,
    this.focusNode,
    this.isFailure = false,
  });
  final MangaChapter chapter;
  final bool primary;
  final bool compact;
  final VoidCallback? onContinue;
  final String? title;
  final String? actionLabel;
  final FocusNode? focusNode;
  final bool isFailure;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final ink = primary ? colors.onPrimaryContainer : colors.onSurface;
    final capName = compact && _capChapterDividerName(context);
    final content = isFailure
        ? M3FeedbackPill(
            title: title,
            message: localizedChapterLabel(context, chapter),
            type: ToastType.error,
            blurBackdrop: false,
          )
        : Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 16,
              vertical: compact ? 10 : 12,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title ??
                      (primary
                          ? appText(
                              context,
                              english: 'Next chapter',
                              arabic: 'الفصل التالي',
                            )
                          : appText(
                              context,
                              english: 'Chapter finished',
                              arabic: 'تم إكمال الفصل',
                            )),
                  textAlign: TextAlign.center,
                  style:
                      (compact
                              ? theme.textTheme.bodySmall
                              : theme.textTheme.bodyMedium)
                          ?.copyWith(color: ink),
                ),
                SizedBox(height: compact ? 4 : 6),
                Text(
                  localizedChapterLabel(context, chapter),
                  maxLines: capName ? 2 : null,
                  overflow: capName ? TextOverflow.ellipsis : TextOverflow.clip,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: ink,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          );
    final rounded = BorderRadius.circular(isFailure ? 28 : 12);
    return Material(
      color: isFailure
          ? Colors.transparent
          : primary
          ? colors.primaryContainer
          : colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: rounded,
        side: BorderSide(
          color: isFailure
              ? Colors.transparent
              : primary
              ? colors.primary.withValues(alpha: .3)
              : colors.outline.withValues(alpha: .2),
        ),
      ),
      child: onContinue == null
          ? content
          : Semantics(
              button: true,
              liveRegion: isFailure,
              label:
                  actionLabel ??
                  appText(
                    context,
                    english:
                        'Continue to next chapter: ${localizedChapterLabel(context, chapter)}',
                    arabic:
                        'متابعة إلى الفصل التالي: ${localizedChapterLabel(context, chapter)}',
                  ),
              child: InkWell(
                key: const ValueKey('manga-reader-next-chapter-transition'),
                onTap: onContinue,
                focusNode: focusNode,
                borderRadius: rounded,
                child: ExcludeSemantics(
                  child: isFailure && focusNode != null
                      ? ListenableBuilder(
                          listenable: focusNode!,
                          child: content,
                          builder: (context, child) => DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: rounded,
                              border: focusNode!.hasFocus
                                  ? Border.all(color: colors.primary, width: 2)
                                  : null,
                            ),
                            position: DecorationPosition.foreground,
                            child: child,
                          ),
                        )
                      : content,
                ),
              ),
            ),
    );
  }
}
