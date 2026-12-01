import '../../../../core/domain/entity/manga.dart';
import '../../../../core/utils/digit_normalization.dart';

/// Which chapters the list shows.
enum MangaChapterFilter { all, unread, downloaded }

/// How many chapters one range of the range menu holds.
const int mangaChapterRangeSize = 50;

/// The chapters in reading order, lowest number first. A source that leaves
/// any chapter without a number keeps its own order, reversed when it lists
/// the newest first, unless [reverseMixedNumbering] is disabled.
List<MangaChapter> mangaChaptersInReadingOrder(
  List<MangaChapter> chapters, {
  bool reverseMixedNumbering = true,
}) {
  var ascending = true;
  var descending = true;
  double? previous;
  for (final chapter in chapters) {
    final number = chapter.number;
    if (number == null) {
      final first = chapters.first.number;
      final last = chapters.last.number;
      return reverseMixedNumbering &&
              first != null &&
              last != null &&
              first > last
          ? chapters.reversed.toList(growable: false)
          : List<MangaChapter>.of(chapters);
    }
    if (previous != null && (ascending || descending)) {
      final order = previous.compareTo(number);
      ascending = ascending && order < 0;
      descending = descending && order > 0;
    }
    previous = number;
  }

  final ordered = List<MangaChapter>.of(chapters);
  if (ascending) return ordered;
  if (descending) {
    for (
      var left = 0, right = ordered.length - 1;
      left < right;
      left++, right--
    ) {
      final first = ordered[left];
      ordered[left] = ordered[right];
      ordered[right] = first;
    }
    return ordered;
  }
  // Sorting ties and irregular lists through the old path preserves which
  // edition comes first for sources with repeated chapter numbers.
  ordered.sort((a, b) => a.number!.compareTo(b.number!));
  return ordered;
}

/// The range menu's groups: consecutive runs of [size] in reading order.
List<List<MangaChapter>> mangaChapterRanges(
  List<MangaChapter> chapters, {
  int size = mangaChapterRangeSize,
}) {
  final ordered = mangaChaptersInReadingOrder(chapters);
  return <List<MangaChapter>>[
    for (var i = 0; i < ordered.length; i += size)
      ordered.sublist(i, (i + size).clamp(0, ordered.length)),
  ];
}

String _number(double value) => value == value.truncateToDouble()
    ? value.toInt().toString()
    : value.toString();

/// "51–100" for a range: its first and last chapter numbers, or its
/// positions when the source numbers none.
String mangaChapterRangeLabel(List<MangaChapter> range, int rangeIndex) {
  final first = range.first.number, last = range.last.number;
  if (first != null && last != null) {
    return first == last
        ? _number(first)
        : '${_number(first)}–${_number(last)}';
  }
  final start = rangeIndex * mangaChapterRangeSize + 1;
  return '$start–${start + range.length - 1}';
}

/// The chapter a typed number means: that chapter, else the first after it
/// (a source can skip numbers), else none when it is past the last.
MangaChapter? mangaChapterForNumber(List<MangaChapter> chapters, double n) {
  for (final chapter in mangaChaptersInReadingOrder(chapters)) {
    final number = chapter.number;
    if (number != null && number >= n) return chapter;
  }
  return null;
}

/// Whether [chapter] answers [query], the way the anime episode search
/// does: a number keeps the chapters whose number starts with it — "1" keeps
/// 1, 10 to 19 and 100 up — and words search the chapter's name.
bool mangaChapterMatchesQuery(MangaChapter chapter, String query) =>
    mangaChapterMatcher(query)(chapter);

final _numericQuery = RegExp(r'^\d+(\.\d*)?$');
final _numberInTitle = RegExp(r'\d+(\.\d+)?');

/// A query's effective text and mode, reusable across edits.
final class MangaChapterSearch {
  factory MangaChapterSearch(String query) {
    final needle = normalizeLocalizedDigits(query).trim().replaceAll(',', '.');
    final numeric = _numericQuery.hasMatch(needle);
    return MangaChapterSearch._(
      numeric ? needle : needle.toLowerCase(),
      numeric,
    );
  }

  const MangaChapterSearch._(this._needle, this._numeric);

  final String _needle;
  final bool _numeric;

  /// An extension in the same mode cannot match a chapter omitted by [other].
  /// Switching modes is not monotonic: numbers and titles are different data.
  bool refines(MangaChapterSearch other) =>
      _numeric == other._numeric && _needle.startsWith(other._needle);

  bool matches(MangaChapter chapter) {
    if (_needle.isEmpty) return true;
    if (!_numeric) return chapter.name.toLowerCase().contains(_needle);
    final number = chapter.number;
    final label = number == null
        ? _numberInTitle
              .firstMatch(normalizeLocalizedDigits(chapter.name))
              ?.group(0)
        : _number(number);
    return label != null && label.startsWith(_needle);
  }
}

/// Prepare once when filtering a list, not once for every chapter in it.
bool Function(MangaChapter) mangaChapterMatcher(String query) =>
    MangaChapterSearch(query).matches;
