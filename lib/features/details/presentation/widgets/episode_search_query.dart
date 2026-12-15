import '../../../../core/extensions/home_section_titles.dart';
import '../../../../core/utils/digit_normalization.dart';

/// Converts localized digits to ASCII so a typed episode number can match.
String normalizeDigits(String input) => normalizeLocalizedDigits(input);

/// Whether one episode answers [query].
///
/// Digits match the episode number from its start — "12" finds 12, and also
/// 120 and 1200, which is what someone typing their way toward a number in a
/// long series wants to see. Anything else is matched against the title, so a
/// half-remembered name works too.
bool episodeMatchesQuery({
  required int number,
  required String name,
  required String query,
}) => EpisodeSearchQuery(query).matches(number, name);

/// A normalized query shared by every row scanned for one search.
class EpisodeSearchQuery {
  EpisodeSearchQuery(String query) : _needle = _normalizeQuery(query);

  // Text copied from a catalogue page may carry RTL markers, kashida or
  // non-breaking spaces. Ignore presentation, never change the typed text.
  static final _explicitEpisode = RegExp(
    r'^(?:(?:ال)?حلقه|episode|ep\.?|#)\s*(\d+)$',
  );

  static String _title(String text) {
    // Normalize clipboard-only characters in one pass so ordinary Arabic
    // and Latin rows do not pay for several regex scans per keystroke.
    StringBuffer? result;
    var start = 0;
    for (var i = 0; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      if (code >= 32 && code < 127) continue;
      final replacement = switch (code) {
        >= 0x660 && <= 0x669 => code - 0x660 + 48,
        >= 0x6f0 && <= 0x6f9 => code - 0x6f0 + 48,
        >= 0xff10 && <= 0xff19 => code - 0xff10 + 48,
        0x61c ||
        0x640 ||
        0x200e ||
        0x200f ||
        >= 0x202a && <= 0x202e ||
        >= 0x2066 && <= 0x2069 => -1,
        0xA0 || 0x202f || >= 9 && <= 13 => 32,
        _ => code,
      };
      if (code == replacement) continue;
      final out = result ??= StringBuffer();
      if (start < i) out.write(text.substring(start, i));
      if (replacement >= 0) out.writeCharCode(replacement);
      start = i + 1;
    }
    if (result == null) return normalizeHomeSectionTitle(text);
    result.write(text.substring(start));
    return normalizeHomeSectionTitle(result.toString());
  }

  static String _normalizeQuery(String raw) {
    final value = _title(raw);
    return _explicitEpisode.firstMatch(value)?[1] ?? value;
  }

  static final _digits = RegExp(r'^\d+$');
  final String _needle;
  late final bool _numberPrefix = _digits.hasMatch(_needle);
  late final int? _numericNeedle = _needle.startsWith('0') && _needle.length > 1
      ? null
      : int.tryParse(_needle);

  bool get isEmpty => _needle.isEmpty;

  bool hasSameNeedle(EpisodeSearchQuery other) => _needle == other._needle;

  /// Extending within the same matching mode only removes possible hits.
  bool refines(EpisodeSearchQuery other) =>
      _numberPrefix == other._numberPrefix && _needle.startsWith(other._needle);

  bool matches(int number, String name) {
    if (isEmpty) return true;
    if (!_numberPrefix) return _title(name).contains(_needle);
    if (number < 0) return false;
    // Keep platform string semantics for unusually large int values (which
    // can use scientific notation in web builds).
    if (number > 9007199254740991) {
      return number.toString().startsWith(_needle);
    }
    final prefix = _numericNeedle;
    if (prefix == null) return false;
    if (prefix == 0) return number == 0;
    while (number > prefix) {
      number ~/= 10;
    }
    return number == prefix;
  }
}
