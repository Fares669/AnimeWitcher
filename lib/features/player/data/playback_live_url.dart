/// The lexical URL heuristic shared by source opens and buffering callbacks.
/// Hold only the most recent URL; the controller clears it at route boundaries.
final class PlaybackLiveUrl {
  String? _lastUrl;
  var _lastResult = false;

  bool isLive(String url) {
    if (_lastUrl == url) return _lastResult;
    final lower = url.toLowerCase();
    final live =
        !lower.startsWith('/') &&
        (lower.startsWith('rtmp://') ||
            lower.startsWith('rtsp://') ||
            lower.startsWith('mms://') ||
            lower.startsWith('udp://') ||
            lower.startsWith('rtp://') ||
            lower.contains('/live/') ||
            lower.contains('/iptv/'));
    _lastUrl = url;
    return _lastResult = live;
  }

  void clear() => _lastUrl = null;
}
