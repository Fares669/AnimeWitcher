import 'package:flutter/widgets.dart';

import '../../../core/domain/entity/manga.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../home/presentation/widgets/latest_manga_chapters_section.dart';
import 'manga_view_all_screen.dart';

/// Builds the shared New Chapters grid without owning either entry's route.
MangaViewAllScreen<MangaLatestChapter> buildNewChaptersViewAllScreen({
  required String title,
  required Future<MangaLatestChapterPage> Function({required int offset})
  loadLatestPage,
  required String Function(MangaLatestChapter entry, int index) heroTagFor,
  required void Function(BuildContext context, MultimediaItem manga)
  onOpenManga,
}) {
  return MangaViewAllScreen<MangaLatestChapter>(
    title: title,
    load: (offset) async {
      final page = await loadLatestPage(offset: offset);
      return (
        items: page.items,
        nextOffset: page.nextOffset,
        hasMore: page.hasMore,
      );
    },
    itemKey: (entry) => '${entry.manga.url}#${entry.chapter.id}',
    itemBuilder: (cardContext, entry, index) => LatestMangaChapterCard(
      entry: entry,
      heroTag: heroTagFor(entry, index),
      onTap: () => onOpenManga(cardContext, entry.manga),
    ),
  );
}
