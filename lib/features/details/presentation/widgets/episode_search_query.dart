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
  EpisodeSearchQuery(String query)
    : _needle = normalizeDigits(query).trim().toLowerCase();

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
    if (!_numberPrefix)
      return normalizeDigits(name).toLowerCase().contains(_needle);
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
