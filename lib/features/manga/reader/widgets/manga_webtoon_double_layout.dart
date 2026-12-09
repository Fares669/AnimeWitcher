/// The paired Webtoon stream stores only chapter sections, not one wrapper
/// and page-index list for every spread. As before, each section begins with
/// its own optional single first page and never pairs across a divider.
final class MangaWebtoonDoubleLayout {
  MangaWebtoonDoubleLayout({
    required this.pageCount,
    required this.singleFirst,
    required Iterable<int> dividerPages,
  }) {
    if (pageCount <= 0) return;
    final starts = <int>[];
    Set<int>? unordered;
    var previous = -1;
    for (final page in dividerPages) {
      if (page < 0 || page >= pageCount) continue;
      if (unordered != null) {
        unordered.add(page);
      } else if (page < previous) {
        // Connected chapters provide monotonically increasing boundaries.
        // Keep arbitrary callers' unsorted input bounded by distinct pages.
        unordered = {...starts, page};
      } else if (page != previous) {
        starts.add(page);
        previous = page;
      }
    }
    if (unordered != null) {
      starts
        ..clear()
        ..addAll(unordered)
        ..sort();
    }

    var first = 0;
    var hasDivider = false;
    for (final end in starts) {
      if (end > first) _appendSection(first, end, hasDivider);
      first = end;
      hasDivider = true;
    }
    _appendSection(first, pageCount, hasDivider);
  }

  void _appendSection(int first, int end, bool hasDivider) {
    _sections.add((
      first: first,
      end: end,
      firstRow: _rowCount,
      hasDivider: hasDivider,
    ));
    final pages = end - first;
    _rowCount +=
        (hasDivider ? 1 : 0) +
        (singleFirst ? 1 + pages ~/ 2 : (pages + 1) ~/ 2);
  }

  final int pageCount;
  final bool singleFirst;
  final _sections = <({int first, int end, int firstRow, bool hasDivider})>[];
  int _rowCount = 0;
  int get rowCount => _rowCount;

  int _floorSection(int position, {required bool byRow}) {
    var low = 0;
    var high = _sections.length;
    while (low + 1 < high) {
      final middle = (low + high) >>> 1;
      final section = _sections[middle];
      if ((byRow ? section.firstRow : section.first) <= position) {
        low = middle;
      } else {
        high = middle;
      }
    }
    return low;
  }

  int rowForPage(int page) {
    if (page < 0 || page >= pageCount) return 0;
    final section = _sections[_floorSection(page, byRow: false)];
    final offset = page - section.first;
    final spread = singleFirst && offset > 0
        ? 1 + (offset - 1) ~/ 2
        : offset ~/ 2;
    return section.firstRow + (section.hasDivider ? 1 : 0) + spread;
  }

  ({int first, int? second, bool divider}) rowAt(int row) {
    RangeError.checkValidIndex(row, this, 'row', rowCount);
    final section = _sections[_floorSection(row, byRow: true)];
    final offset = row - section.firstRow - (section.hasDivider ? 1 : 0);
    if (offset < 0) return (first: section.first, second: null, divider: true);
    if (singleFirst && offset == 0) {
      return (first: section.first, second: null, divider: false);
    }
    final first =
        section.first + (singleFirst ? 1 + (offset - 1) * 2 : offset * 2);
    final second = first + 1;
    return (
      first: first,
      second: second < section.end ? second : null,
      divider: false,
    );
  }
}
