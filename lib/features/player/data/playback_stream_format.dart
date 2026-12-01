final _dashUrlPattern = RegExp(
  r'\.mpd|/dash/|format=mpd|type=mpd',
  caseSensitive: false,
);

/// Keep provider marker matching anywhere in the URL, including its query.
/// Long signed URLs are scanned without constructing a lowercase copy. Short
/// URL checks use the cheaper direct string operations.
bool isPlaybackDashStreamUrl(String url) {
  if (url.length >= 256) return _dashUrlPattern.hasMatch(url);
  final lower = url.toLowerCase();
  return lower.contains('.mpd') ||
      lower.contains('/dash/') ||
      lower.contains('format=mpd') ||
      lower.contains('type=mpd');
}
