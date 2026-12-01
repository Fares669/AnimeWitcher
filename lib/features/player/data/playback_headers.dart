import '../../../core/network/http_defaults.dart';

/// Returns a request-owned map, adding an agent only when the source has none.
Map<String, String> copyPlaybackHeaders(Map<String, String>? source) {
  final headers = <String, String>{...?source};
  final hasUserAgent =
      headers.containsKey('User-Agent') ||
      headers.containsKey('user-agent') ||
      headers.keys.any(
        (key) => key.length == 10 && key.toLowerCase() == 'user-agent',
      );
  if (!hasUserAgent) headers['User-Agent'] = kDefaultBrowserUserAgent;
  return headers;
}
