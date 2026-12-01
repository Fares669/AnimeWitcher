import 'dart:io';

final _strongETag = RegExp(r'^[ \t]*"[\x21\x23-\x7e\x80-\xff]*"[ \t]*$');
final _httpWhitespace = RegExp(r'^[ \t]+|[ \t]+$');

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
  final responseAt = _parseValidatorDate(date);
  if (modifiedAt == null || responseAt == null) return null;
  // RFC 9110 8.8.2.2: without same-clock evidence, allow a clock-skew margin.
  return responseAt.difference(modifiedAt) >= const Duration(seconds: 60)
      ? modified
      : null;
}

DateTime? _parseValidatorDate(String? raw) {
  if (raw == null) return null;
  final value = raw.replaceAll(_httpWhitespace, '');
  // Senders must use IMF-fixdate; do not rewrite obsolete dates for If-Range.
  if (value.length != 29 || value[3] != ',') return null;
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
