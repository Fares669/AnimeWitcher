/// Replaces Arabic-Indic and Eastern Arabic-Indic digits with ASCII digits.
String normalizeLocalizedDigits(String value) {
  StringBuffer? result;
  var start = 0;
  for (var i = 0; i < value.length; i++) {
    final code = value.codeUnitAt(i);
    final int digit;
    if (code >= 0x0660 && code <= 0x0669) {
      digit = code - 0x0660;
    } else if (code >= 0x06f0 && code <= 0x06f9) {
      digit = code - 0x06f0;
    } else {
      continue;
    }
    result ??= StringBuffer();
    if (start < i) result.write(value.substring(start, i));
    result.writeCharCode(0x30 + digit);
    start = i + 1;
  }
  if (result == null) return value;
  if (start < value.length) result.write(value.substring(start));
  return result.toString();
}
