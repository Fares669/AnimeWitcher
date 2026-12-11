import 'dart:collection';

import '../../../../core/domain/entity/manga.dart';
import '../../../../core/utils/digit_normalization.dart';

/// Which chapters the list shows.
enum MangaChapterFilter { all, unread, downloaded }

/// How many chapters one range of the range menu holds.
const int mangaChapterRangeSize = 50;

enum _ChapterOrder { source, reversed, reversedMixed, sorted }

/// A catalog snapshot owned by Details, not by its provider's working list.
/// Only this type guarantees that retaining a reader view cannot observe edits.
final class _MangaChapterCatalogSnapshot
    extends UnmodifiableListView<MangaChapter> {
  factory _MangaChapterCatalogSnapshot(Iterable<MangaChapter> chapters) =>
      _MangaChapterCatalogSnapshot._(List<MangaChapter>.unmodifiable(chapters));

  _MangaChapterCatalogSnapshot._(this._frozen) : super(_frozen);

  final List<MangaChapter> _frozen;
  late final _readerOrder = _chapterOrder(_frozen, reverseMixedNumbering: true);
  late final _reversed = _ReversedReaderCatalog(_frozen);

  // Keep the original backing list's read path for Details' own row mapping.
  @override
  MangaChapter operator [](int index) => _frozen[index];

  @override
  Iterator<MangaChapter> get iterator => _frozen.iterator;

  @override
  List<MangaChapter> sublist(int start, [int? end]) =>
      _frozen.sublist(start, end);
}

final class _ReversedReaderCatalog extends UnmodifiableListView<MangaChapter> {
  _ReversedReaderCatalog(this._frozen) : super(_frozen.reversed);

  final List<MangaChapter> _frozen;

  @override
  int get length => _frozen.length;

  @override
  MangaChapter operator [](int index) => _frozen[_frozen.length - 1 - index];
}

/// Small catalogs keep the plain list-and-copy path; there's little to save.
List<MangaChapter> freezeMangaChapterCatalog(List<MangaChapter> chapters) =>
    chapters.length < 96
    ? List<MangaChapter>.unmodifiable(chapters)
    : _MangaChapterCatalogSnapshot(chapters);

_ChapterOrder _chapterOrder(
  List<MangaChapter> chapters, {
  required bool reverseMixedNumbering,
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
          ? _ChapterOrder.reversedMixed
          : _ChapterOrder.source;
    }
    if (previous != null && (ascending || descending)) {
      final order = previous.compareTo(number);
      ascending = ascending && order < 0;
      descending = descending && order > 0;
    }
    previous = number;
  }
  if (ascending) return _ChapterOrder.source;
  if (descending) return _ChapterOrder.reversed;
  return _ChapterOrder.sorted;
}

List<MangaChapter> _sortChapterCopy(List<MangaChapter> chapters) =>
    List<MangaChapter>.of(chapters)
      ..sort((a, b) => a.number!.compareTo(b.number!));

/// One scan of a published chapter snapshot. A source-order list or reverse
/// traversal can be walked directly without copying every chapter reference.
Iterable<MangaChapter> mangaChapterReadingOrderView(
  List<MangaChapter> chapters, {
  bool reverseMixedNumbering = true,
}) => switch (_chapterOrder(
  chapters,
  reverseMixedNumbering: reverseMixedNumbering,
)) {
  _ChapterOrder.source => chapters,
  _ChapterOrder.reversed || _ChapterOrder.reversedMixed => chapters.reversed,
  _ChapterOrder.sorted => _sortChapterCopy(chapters),
};

/// Reuse the order proof only for a published catalog. The uncommon sort
/// still builds its own list for each read so opening the read controls does
/// not retain a second catalog for the lifetime of Details.
Iterable<MangaChapter> Function() planMangaChapterReadingOrder(
  List<MangaChapter> chapters, {
  bool reverseMixedNumbering = true,
}) {
  final order = _chapterOrder(
    chapters,
    reverseMixedNumbering: reverseMixedNumbering,
  );
  switch (order) {
    case _ChapterOrder.source:
      return () => chapters;
    case _ChapterOrder.reversed:
    case _ChapterOrder.reversedMixed:
      final reversed = chapters.reversed;
      return () => reversed;
    case _ChapterOrder.sorted:
      return () => _sortChapterCopy(chapters);
  }
}

/// A detached reading-order snapshot for callers that retain or index it.
List<MangaChapter> mangaChaptersInReadingOrder(
  List<MangaChapter> chapters, {
  bool reverseMixedNumbering = true,
}) {
  final order = _chapterOrder(
    chapters,
    reverseMixedNumbering: reverseMixedNumbering,
  );
  return _detachedChapterOrder(chapters, order);
}

/// An indexable, immutable reader catalog. Preserve the detached copy for
/// unknown callers and irregular numbering, including tied editions.
List<MangaChapter> mangaChaptersForReader(List<MangaChapter> chapters) {
  if (chapters is _MangaChapterCatalogSnapshot) {
    return switch (chapters._readerOrder) {
      _ChapterOrder.source => chapters._frozen,
      _ChapterOrder.reversed ||
      _ChapterOrder.reversedMixed => chapters._reversed,
      _ChapterOrder.sorted => UnmodifiableListView(
        _sortChapterCopy(chapters._frozen),
      ),
    };
  }
  return UnmodifiableListView(mangaChaptersInReadingOrder(chapters));
}

List<MangaChapter> _detachedChapterOrder(
  List<MangaChapter> chapters,
  _ChapterOrder order,
) {
  switch (order) {
    case _ChapterOrder.source:
      return List<MangaChapter>.of(chapters);
    case _ChapterOrder.reversed:
      final ordered = List<MangaChapter>.of(chapters);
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
    case _ChapterOrder.reversedMixed:
      return chapters.reversed.toList(growable: false);
    case _ChapterOrder.sorted:
      // Keep the existing comparator and the order of tied editions.
      return _sortChapterCopy(chapters);
  }
}

/// The range menu's groups: consecutive runs of [size] in reading order.
List<List<MangaChapter>> mangaChapterRanges(
  List<MangaChapter> chapters, {
  int size = mangaChapterRangeSize,
}) {
  final order = _chapterOrder(chapters, reverseMixedNumbering: true);
  if (size > 0 &&
      (order == _ChapterOrder.reversed ||
          order == _ChapterOrder.reversedMixed)) {
    // The groups own their rows. Write them in reading order directly
    // instead of reversing another full catalog first.
    final length = chapters.length;
    return [
      for (var start = 0; start < length; start += size)
        List<MangaChapter>.generate(
          size.clamp(0, length - start),
          (offset) => chapters[length - start - 1 - offset],
        ),
    ];
  }
  // Sorting the irregular fallback still requires a detached whole list.
  final ordered = order == _ChapterOrder.source
      ? chapters
      : _detachedChapterOrder(chapters, order);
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
final _numberInTitle = RegExp(r'\d+(?:[.,٫]\d+)?');
final _explicitChapterNumber = RegExp(
  r'(?:^|[\s\-–:،(])(?:الفصل|فصل|chapter|ch\.)\s*[:#-]?\s*(\d+(?:[.,٫]\d+)?)',
  caseSensitive: false,
);
final _wideChapterNumber = RegExp(r'[０-９．]');
final _textDecimalMark = RegExp(r'(\d)[,٫](?=\d|$)');
final _textContainsNumber = RegExp(r'\d');

String _chapterDigits(String value) => normalizeLocalizedDigits(value)
    .replaceAllMapped(_wideChapterNumber, (match) {
      final code = match[0]!.codeUnitAt(0);
      return code == 0xff0e ? '.' : String.fromCharCode(0x30 + code - 0xff10);
    });

String _chapterText(String value) =>
    _chapterDigits(value)
        .replaceAllMapped(_textDecimalMark, (m) => '${m[1]}.')
        .toLowerCase();

String? _chapterNumberFromTitle(String title) {
  final label = _chapterDigits(title);
  return (_explicitChapterNumber.firstMatch(label)?.group(1) ??
          _numberInTitle.firstMatch(label)?.group(0))
      ?.replaceAll('٫', '.')
      .replaceAll(',', '.');
}

/// A query's effective text and mode, reusable across edits.
final class MangaChapterSearch {
  factory MangaChapterSearch(String query) {
    final raw = query.trim();
    final needle = _chapterDigits(raw)
        .replaceAll(',', '.')
        .replaceAll('٫', '.');
    final numeric = _numericQuery.hasMatch(needle);
    final integerPrefix = numeric && needle.length < 10 && !needle.contains('.')
        ? int.tryParse(needle)
        : null;
    return MangaChapterSearch._(
      numeric ? needle : _chapterText(raw),
      numeric,
      integerPrefix,
      integerPrefix == null
          ? null
          : (integerPrefix == 0 ? 1 : integerPrefix * 10),
      !numeric && _textContainsNumber.hasMatch(needle),
    );
  }

  const MangaChapterSearch._(
    this._needle,
    this._numeric,
    this._integerPrefix,
    this._nextIntegerPrefix,
    this._mixedNumbers,
  );

  final String _needle;
  final bool _numeric;
  final int? _integerPrefix;
  final int? _nextIntegerPrefix;
  final bool _mixedNumbers;

  /// An extension in the same mode cannot match a chapter omitted by [other].
  /// Switching modes is not monotonic: numbers and titles are different data.
  bool refines(MangaChapterSearch other) =>
      _numeric == other._numeric && _needle.startsWith(other._needle);

  bool matches(MangaChapter chapter) {
    if (_needle.isEmpty) return true;
    if (!_numeric) {
      final name = chapter.name.toLowerCase();
      // Leave the common plain word match cheap. Only a query with digits
      // needs the title's localized number spellings normalized as well.
      return name.contains(_needle) ||
          (_mixedNumbers && _chapterText(name).contains(_needle));
    }
    final number = chapter.number;
    final prefix = _integerPrefix;
    if (prefix != null &&
        number != null &&
        number >= 0 &&
        number <= 999999999 &&
        number == number.truncateToDouble()) {
      // Ordinary integer chapter numbers need no decimal string allocation.
      // Keep fractional, signed, nonfinite and very large values on the
      // exact formatting path used by the public matcher.
      if (_needle.length > 1 && _needle.codeUnitAt(0) == 0x30) return false;
      if (prefix == 0) return number == 0;
      var candidate = number.toInt();
      final upper = _nextIntegerPrefix!;
      while (candidate >= upper) {
        candidate ~/= 10;
      }
      return candidate == prefix;
    }
    final label = number == null
        ? _chapterNumberFromTitle(chapter.name)
        : _number(number);
    return label != null && label.startsWith(_needle);
  }
}

/// Prepare once when filtering a list, not once for every chapter in it.
bool Function(MangaChapter) mangaChapterMatcher(String query) =>
    MangaChapterSearch(query).matches;
