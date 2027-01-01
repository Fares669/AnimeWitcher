import '../../../core/domain/entity/manga.dart';
import '../../../core/utils/digit_normalization.dart';

/// A one-entry metadata lookup for a frozen reader catalogue. Reading
/// progress and account membership are deliberately not part of this cache.
final class MangaReaderDuplicateChapters {
  ({
    List<MangaChapter> catalogue,
    MangaChapter chapter,
    List<MangaChapter> matches,
  })? _last;

  List<MangaChapter> matchingSiblings(
    List<MangaChapter> catalogue,
    MangaChapter chapter,
  ) {
    final previous = _last;
    if (previous != null &&
        identical(previous.catalogue, catalogue) &&
        identical(previous.chapter, chapter)) {
      return previous.matches;
    }

    final currentNumber = _duplicateReadChapterNumber(chapter);
    final matches = currentNumber == null
        ? const <MangaChapter>[]
        : List<MangaChapter>.unmodifiable([
            for (final sibling in catalogue)
              if (sibling.id != chapter.id &&
                  _duplicateReadChapterNumber(sibling) == currentNumber)
                sibling,
          ]);
    _last = (catalogue: catalogue, chapter: chapter, matches: matches);
    return matches;
  }

  static final _bareDuplicateChapterLabel = RegExp(r'^\d+(?:[.,٫]\d+)?$');
  static final _namedDuplicateChapterLabel = RegExp(
    r'^(?:(?:volume|vol\.?|المجلد|مجلد)\s*[:#]?\s*\d+\s*(?:[,،:–—-]\s*)?)?'
    r'(?:chapter|ch\.?|الفصل|فصل)\s*[:#]?\s*(\d+(?:[.,٫]\d+)?)'
    r'(?:\s*(?::|[-–—]\s+)\s*\P{Nd}+)?$',
    caseSensitive: false,
    unicode: true,
  );

  // Unlike browsing/search, this lookup can mark another chapter as read.
  // With no structured number, require a whole numeric label or an explicit
  // chapter label (optionally after a volume), not a year, range or first digit.
  static double? _duplicateReadChapterNumber(MangaChapter chapter) {
    final structured = chapter.number;
    if (structured != null) return structured.isFinite ? structured : null;

    final label = normalizeLocalizedDigits(chapter.name.trim());
    final number =
        _namedDuplicateChapterLabel.firstMatch(label)?.group(1) ??
        (_bareDuplicateChapterLabel.hasMatch(label) ? label : null);
    if (number == null) return null;
    final parsed = double.tryParse(
      number.replaceAll(',', '.').replaceAll('٫', '.'),
    );
    return parsed != null && parsed.isFinite ? parsed : null;
  }
}
