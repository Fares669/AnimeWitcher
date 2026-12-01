/// A paged spread never crosses a seam. Direct arithmetic avoids building
/// rows for the entire chapter when only a few spreads are mounted.
class MangaPagedDoubleLayout {
  const MangaPagedDoubleLayout({
    required this.pageCount,
    required this.singleFirst,
  });

  final int pageCount;
  final bool singleFirst;

  int get length =>
      pageCount == 0 ? 0 : (pageCount + (singleFirst ? 2 : 1)) ~/ 2;

  int firstPage(int spread) =>
      singleFirst && spread != 0 ? spread * 2 - 1 : spread * 2;

  int? secondPage(int spread) {
    if (singleFirst && spread == 0) return null;
    final next = firstPage(spread) + 1;
    return next < pageCount ? next : null;
  }

  int spreadForPage(int page) {
    if (page < 0 || page >= pageCount) return 0;
    return singleFirst ? (page + 1) ~/ 2 : page ~/ 2;
  }
}
