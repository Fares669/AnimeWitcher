import 'dart:io';

final _strongETag = RegExp(r'^[ \t]*"[\x21\x23-\x7e\x80-\xff]*"[ \t]*$');

/// Returns an unchanged response validator eligible for If-Range, or null.
///
/// No validator means callers must retain their full byte-verification path.
String? downloadIfRangeValidator(Map<String, String>? headers) {
  if (headers == null) return null;
  String? etag;
  String? modified;
  String? date;
  var duplicateETag = false;
  var duplicateDate = false;
  for (final entry in headers.entries) {
    switch (entry.key.toLowerCase()) {
      case 'etag':
        duplicateETag |= etag != null;
        etag = entry.value;
      case 'last-modified':
        duplicateDate |= modified != null;
        modified = entry.value;
      case 'date':
        duplicateDate |= date != null;
        date = entry.value;
    }
  }
  if (etag != null) {
    // RFC 9110 13.1.5 forbids date fallback when an entity tag is present.
    return !duplicateETag && _strongETag.stringMatch(etag) == etag
        ? etag
        : null;
  }
  if (duplicateDate) return null;
  final modifiedAt = _parseValidatorDate(modified);
  if (modifiedAt == null) return null;
  final responseAt = _parseValidatorDate(date);
  if (responseAt == null) return null;
  // RFC 9110 8.8.2.2: without same-clock evidence, allow a clock-skew margin.
  return responseAt.difference(modifiedAt) >= const Duration(seconds: 60)
      ? modified
      : null;
}

DateTime? _parseValidatorDate(String? raw) {
  if (raw == null) return null;
  var first = 0;
  var end = raw.length;
  // HTTP optional whitespace is ASCII space or HTAB, not Unicode trim().
  while (first < end && _isHttpOptionalSpace(raw.codeUnitAt(first))) {
    first++;
  }
  while (end > first && _isHttpOptionalSpace(raw.codeUnitAt(end - 1))) {
    end--;
  }
  // Senders must use IMF-fixdate; do not rewrite obsolete dates for If-Range.
  if (end - first != 29 || raw.codeUnitAt(first + 3) != 0x2c) return null;
  final value = first == 0 && end == raw.length
      ? raw
      : raw.substring(first, end);
  try {
    final parsed = HttpDate.parse(value);
    // HttpDate.parse otherwise accepts overflowing fields and wrong weekdays.
    return HttpDate.format(parsed) == value ? parsed : null;
  } on HttpException {
    return null;
  } on FormatException {
    return null;
  }
}

bool _isHttpOptionalSpace(int unit) => unit == 0x20 || unit == 0x09;

final _wideOwnedDownloadRange = RegExp(r'^bytes=(\d+)-(\d+)$');

/// Parses the exact single range format used by durable download task headers.
/// This is intentionally narrower than a general HTTP Range parser.
(int, int)? parseOwnedDownloadRangeHeaderV2(String? value) {
  const prefix = 'bytes=';
  if (value == null || !value.startsWith(prefix)) return null;
  final length = value.length;
  final divider = value.indexOf('-', prefix.length);
  if (divider <= prefix.length || divider == length - 1) return null;
  // Keep the existing parse semantics for wider numbers, including leading
  // zeros and overflow. At most 15 digits can be accumulated exactly even
  // on a Dart target backed by IEEE-754 doubles.
  if (divider - prefix.length > 15 || length - divider - 1 > 15) {
    final match = _wideOwnedDownloadRange.firstMatch(value);
    if (match == null) return null;
    final start = int.tryParse(match[1]!);
    final end = int.tryParse(match[2]!);
    if (start == null || end == null || start < 0 || end < start) return null;
    return (start, end);
  }
  var start = 0;
  for (var index = prefix.length; index < divider; index++) {
    final digit = value.codeUnitAt(index) - 0x30;
    if (digit < 0 || digit > 9) return null;
    start = start * 10 + digit;
  }
  var end = 0;
  for (var index = divider + 1; index < length; index++) {
    final digit = value.codeUnitAt(index) - 0x30;
    if (digit < 0 || digit > 9) return null;
    end = end * 10 + digit;
  }
  return end < start ? null : (start, end);
}
