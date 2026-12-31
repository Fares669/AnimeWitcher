import 'digit_normalization.dart';
import 'episode_label.dart';

/// Display-only English titles from the existing AniZip mappings response.
///
/// The regular episode map is keyed by catalog numbering, while AniZip's
/// season/episode and absolute fields describe its TVDB match. Do not copy
/// titles from an artwork fallback or use this index to drive playback.
final class AniZipEnglishEpisodeTitles {
  AniZipEnglishEpisodeTitles(Map<Object?, Object?> rows)
    : _titles = _index(rows);

  final Map<int, ({int season, int episode, int? absolute, String title})>
  _titles;

  static final _letter = RegExp(r'[A-Za-z]');
  static final _nonLatinScript = RegExp(
    r'[\u0400-\u052f\u0590-\u077f\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]',
  );
  static final _honorific = RegExp(
    r'(?:[-‐‑–](?:san|sama|kun|chan|senpai|sensei|dono)\b|(?:^|\s)(?:san|sama|kun|chan|senpai|sensei|dono)\W*$)',
    caseSensitive: false,
  );
  static final _placeholder = RegExp(
    r'^(?:(?:episode|ep)\.?\s*[-:# ]*\d+(?:[.,]\d+)?(?:\s*\((?:final|last|special)\))?|'
    r'untitled(?: episode)?|unknown(?: title| episode)?|no title|'
    r'n[/.]?a|none|null|tba|tbd|to be announced|to be determined)\.?$',
    caseSensitive: false,
  );
  static final _compareMarks = RegExp(r'[^a-z0-9]');

  /// Cheap presence check before building an index for a modern payload.
  static bool containsEnglishField(Map<Object?, Object?> row) =>
      containsEnglishTitleMap(row['title']);

  static bool containsEnglishTitleMap(Object? titles) =>
      titles is Map && titles['en'] is String;

  static String? _read(Map<Object?, Object?> row) {
    final titles = row['title'];
    if (titles is! Map || titles['en'] is! String) return null;
    final value = (titles['en'] as String).trim();
    if (!_letter.hasMatch(value) ||
        _nonLatinScript.hasMatch(value) ||
        _honorific.hasMatch(value) ||
        _placeholder.hasMatch(value) ||
        isGenericEpisodeTitle(value) ||
        isStandaloneEpisodeLabel(value)) {
      return null;
    }

    // Some upstream rows copy the romanized title into the English slot.
    // Shared names are retained as source text rather than guessed here.
    final normalized = value.toLowerCase().replaceAll(_compareMarks, '');
    for (final key in const ['x-jat', 'ja-Latn', 'romaji', 'romanized', 'ja']) {
      final alternate = titles[key];
      if (alternate is String &&
          alternate.toLowerCase().replaceAll(_compareMarks, '') == normalized) {
        return null;
      }
    }
    return value;
  }

  static int? _positiveInt(Object? raw) {
    final int? number = raw is int
        ? raw
        : raw is String
        ? int.tryParse(raw.trim())
        : null;
    return number != null && number > 0 ? number : null;
  }

  static Map<int, ({int season, int episode, int? absolute, String title})>
  _index(Map<Object?, Object?> rows) {
    final candidates =
        <int, ({int season, int episode, int? absolute, String title})>{};
    final duplicates = <(int, int)>{};
    final seen = <(int, int)>{};
    final duplicateAbsolutes = <int>{};
    final seenAbsolutes = <int>{};

    for (final entry in rows.entries) {
      final row = entry.value;
      if (row is! Map) continue;
      final season = _positiveInt(row['seasonNumber']);
      final number = _positiveInt(row['episodeNumber']);
      final absolute = _positiveInt(row['absoluteEpisodeNumber']);
      if (absolute != null && !seenAbsolutes.add(absolute)) {
        duplicateAbsolutes.add(absolute);
      }
      if (season == null || number == null) continue;
      if (!seen.add((season, number))) duplicates.add((season, number));

      final key = _positiveInt(entry.key);
      if (key == null || '${entry.key}' != '$key') continue;
      // 'S1', decimals, and an inconsistent AniDB episode label are not
      // confirmed regular episodes, even if an image could be borrowed.
      final declared = row['episode'];
      if (declared != null && _positiveInt(declared) != key) continue;
      if (row['absoluteEpisodeNumber'] != null && absolute == null) continue;
      final title = _read(row);
      if (title != null) {
        candidates[key] = (
          season: season,
          episode: number,
          absolute: absolute,
          title: title,
        );
      }
    }

    candidates.removeWhere(
      (_, value) =>
          duplicates.contains((value.season, value.episode)) ||
          duplicateAbsolutes.contains(value.absolute),
    );
    return candidates;
  }

  String? forEpisode(int number, {required int sourceSeason}) {
    final row = _titles[number];
    if (row == null || sourceSeason < 0) return null;
    if (sourceSeason > 1) {
      return row.season == sourceSeason && row.episode == number
          ? row.title
          : null;
    }
    if (row.season == 1) {
      return row.episode == number &&
              (row.absolute == null || row.absolute == number)
          ? row.title
          : null;
    }
    // Long-running catalogs often store one season locally. A higher TVDB
    // season is safe only when the exact catalog key AND absolute number
    // identify the same regular episode, not by guessing a season offset.
    return row.absolute == number && row.episode < number ? row.title : null;
  }
}

final _regularSourceNumber = RegExp(r'^(\d+)(?:[.,٫]0+)?$');

/// Reject URL suffixes, document-id fallbacks and truncated season specials.
bool aniZipMatchesSourceEpisodeNumber(String? raw, int episode) {
  if (raw == null || episode < 1) return false;
  final number = normalizeLocalizedDigits(raw.trim());
  final integerPart = _regularSourceNumber.firstMatch(number)?.group(1);
  return integerPart != null && int.tryParse(integerPart) == episode;
}

/// Suppress labels when more than one source row claims the same number.
Set<int> duplicateAniZipSourceEpisodeNumbers(Iterable<int> numbers) {
  final seen = <int>{};
  final duplicates = <int>{};
  for (final number in numbers) {
    if (number > 0 && !seen.add(number)) duplicates.add(number);
  }
  return duplicates;
}
