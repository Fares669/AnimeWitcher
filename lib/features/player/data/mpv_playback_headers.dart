/// libavformat expects CRLF after every header, including the last one.
/// The caller controls header casing and order before serialization.
String encodeMpvPlaybackHeaders(Map<String, String> headers) {
  if (headers.isEmpty) return '';
  final buffer = StringBuffer();
  headers.forEach((key, value) {
    buffer.write('$key: $value\r\n');
  });
  return buffer.toString();
}
