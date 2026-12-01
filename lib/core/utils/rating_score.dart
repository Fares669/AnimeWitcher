import 'digit_normalization.dart';

final _decimalToken = RegExp(r'[0-9]+(?:[.][0-9]+)?');

/// Reads the first unsigned, dot-decimal score after normalizing Arabic digits.
double? parsePositiveRatingScore(String? raw) {
  final input = (raw ?? '').trim();
  if (input.isEmpty) return null;
  // Catalog ratings normally arrive as a plain ASCII decimal. Keep the
  // original first-token rule for labels, localized digits and other input.
  final token = _isAsciiDecimal(input)
      ? input
      : _decimalToken.stringMatch(normalizeLocalizedDigits(input));
  final score = token == null ? null : double.tryParse(token);
  return score == null || score <= 0 ? null : score;
}

bool _isAsciiDecimal(String value) {
  var dot = false;
  for (var index = 0; index < value.length; index++) {
    final unit = value.codeUnitAt(index);
    if (unit >= 0x30 && unit <= 0x39) continue;
    if (unit == 0x2e && !dot && index > 0 && index < value.length - 1) {
      dot = true;
      continue;
    }
    return false;
  }
  return true;
}

String formatRatingScore(double score) {
  final fixed = score.toStringAsFixed(2);
  var end = fixed.length;
  while (end > 0 && fixed.codeUnitAt(end - 1) == 0x30) {
    end--;
  }
  if (end > 0 && fixed.codeUnitAt(end - 1) == 0x2e) end--;
  return end == fixed.length ? fixed : fixed.substring(0, end);
}
