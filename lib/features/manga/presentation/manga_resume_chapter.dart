import '../../../core/domain/entity/manga.dart';
import '../../../core/storage/manga_reading_repository.dart';
import 'widgets/manga_chapter_browse.dart';

/// What the read button on a manga's page does next.
enum MangaResumeKind {
  /// Nothing finished yet: open the first chapter.
  start,

  /// A chapter was left part-way: go back to it.
  resume,

  /// Earlier chapters are finished: open the first one still to read.
  next,
}

final class MangaResumeTarget {
  const MangaResumeTarget(this.chapter, this.kind);

  final MangaChapter chapter;
  final MangaResumeKind kind;
}

/// Where reading picks up: the first chapter, in reading order, that is
/// not finished — a part-read chapter is picked up again, an untouched
/// one is next, and marking chapters unread moves the button back to
/// them. With every chapter finished it offers the first one again
/// rather than pointing back at the last chapter read.
///
/// Reading order is by chapter number, lowest first, so the answer does
/// not depend on the order the source lists them or the order the list
/// is shown. If any chapter has no number, the source's order is kept.
MangaResumeTarget? mangaResumeTarget(
  List<MangaChapter> chapters,
  MangaReadingProgress? Function(MangaChapter chapter) progressOf,
) {
  if (chapters.isEmpty) return null;
  final ordered = mangaChapterReadingOrderView(
    chapters,
    reverseMixedNumbering: false,
  );
  return _resumeFromReadingOrder(
    ordered,
    (chapter) => _state(progressOf(chapter)),
  );
}

/// Reading order for one published manga chapter catalog, independent of
/// subsequent local or cloud reading progress updates.
final class MangaResumeChapterPlan {
  MangaResumeChapterPlan(List<MangaChapter> chapters)
    : _ordered = planMangaChapterReadingOrder(
        chapters,
        reverseMixedNumbering: false,
      );

  final Iterable<MangaChapter> Function() _ordered;

  MangaResumeTarget? resolve(
    MangaReadingProgress? Function(MangaChapter chapter) progressOf,
  ) => resolveState((chapter) => _state(progressOf(chapter)));

  MangaResumeTarget? resolveState(
    ({bool isRead, bool partRead}) Function(MangaChapter chapter) stateOf,
  ) {
    final ordered = _ordered();
    return ordered.isEmpty ? null : _resumeFromReadingOrder(ordered, stateOf);
  }
}

({bool isRead, bool partRead}) _state(MangaReadingProgress? value) => (
  isRead: value?.isRead ?? false,
  partRead:
      value != null &&
      !value.isRead &&
      value.pagesRead > 0 &&
      value.pagesRead < value.pageCount,
);

MangaResumeTarget _resumeFromReadingOrder(
  Iterable<MangaChapter> ordered,
  ({bool isRead, bool partRead}) Function(MangaChapter chapter) stateOf,
) {
  var someFinished = false;
  MangaChapter? firstUnfinished;
  for (final chapter in ordered) {
    final state = stateOf(chapter);
    if (state.isRead) {
      if (firstUnfinished != null) {
        return MangaResumeTarget(firstUnfinished, MangaResumeKind.next);
      }
      someFinished = true;
      continue;
    }
    if (firstUnfinished != null) {
      // An earlier untouched chapter is still the target. Keep looking only
      // to distinguish Start from Next, not for a different chapter.
      continue;
    }
    if (state.partRead) {
      return MangaResumeTarget(chapter, MangaResumeKind.resume);
    }
    if (someFinished) {
      return MangaResumeTarget(chapter, MangaResumeKind.next);
    }
    firstUnfinished = chapter;
  }
  return MangaResumeTarget(
    firstUnfinished ?? ordered.first,
    MangaResumeKind.start,
  );
}
