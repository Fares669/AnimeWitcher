import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/storage/manga_reading_repository.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../details/presentation/widgets/episode_action_chip.dart';
import '../../../manga/presentation/widgets/manga_chapter_row.dart';
import '../downloads_provider.dart';

class CompletedDownloadChapterCard extends ConsumerWidget {
  const CompletedDownloadChapterCard({
    super.key,
    required this.item,
    required this.onOpen,
    required this.onDelete,
    this.deletePending,
    this.focusNode,
    this.selecting = false,
    this.selected = false,
  });

  final DownloadItem item;
  final VoidCallback onOpen;
  final VoidCallback onDelete;
  final ValueListenable<bool>? deletePending;
  final FocusNode? focusNode;
  final bool selecting;
  final bool selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chapter = item.chapter;
    final l10n = AppLocalizations.of(context);
    if (chapter == null) {
      // A damaged index row must not hide a saved folder or make it
      // impossible to manage. No reader route can be built without a chapter.
      return ListTile(
        focusNode: focusNode,
        leading: const Icon(Icons.info_outline_rounded),
        title: Text(
          appText(
            context,
            english: 'Chapter details unavailable',
            arabic: 'بيانات الفصل غير متوفرة',
          ),
        ),
        selected: selected,
        onTap: selecting ? onOpen : null,
        trailing: _watchDeleteAction(
          (busy) => IconButton(
            tooltip: selecting
                ? appText(
                    context,
                    english: 'Toggle selection',
                    arabic: 'تبديل التحديد',
                  )
                : l10n?.mangaDeleteChapter ?? 'حذف الفصل',
            onPressed: busy ? null : onDelete,
            icon: Icon(
              selecting
                  ? (selected
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded)
                  : Icons.delete_outline_rounded,
            ),
          ),
        ),
      );
    }

    ref.watch(mangaReadingRevisionProvider);
    final repository = ref.watch(mangaReadingRepositoryProvider);
    final progress = repository.get(chapter.mangaId, chapter.id);

    return MangaChapterRow(
      chapter: chapter,
      progress: progress,
      focusNode: focusNode,
      onTap: onOpen,
      selected: selected,
      selecting: selecting,
      action: _watchDeleteAction(
        (busy) => EpisodeActionChip(
          size: kMinInteractiveDimension,
          tooltip: l10n?.mangaDeleteChapter ?? 'حذف الفصل',
          onPressed: onDelete,
          enabled: !busy,
          icon: Icons.delete_outline_rounded,
          color: Theme.of(context).colorScheme.error,
        ),
      ),
    );
  }

  Widget _watchDeleteAction(Widget Function(bool busy) buildAction) {
    // The fallback card reuses this target for selection, not deletion.
    final pending = selecting ? null : deletePending;
    if (pending == null) return buildAction(false);
    return ValueListenableBuilder<bool>(
      valueListenable: pending,
      builder: (_, busy, _) => buildAction(busy),
    );
  }
}
