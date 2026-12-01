/// Preserve the player's filename-only WebVTT detection, without copying
/// an entire (often signed) URL to compare its final four ASCII characters.
String externalSubtitleMimeType(String url) {
  final offset = url.length - 4;
  final isWebVtt =
      offset >= 0 &&
      url.codeUnitAt(offset) == 0x2e &&
      (url.codeUnitAt(offset + 1) | 0x20) == 0x76 &&
      (url.codeUnitAt(offset + 2) | 0x20) == 0x74 &&
      (url.codeUnitAt(offset + 3) | 0x20) == 0x74;
  return isWebVtt ? 'text/vtt' : 'application/x-subrip';
}
