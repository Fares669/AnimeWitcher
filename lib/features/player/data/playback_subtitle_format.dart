import '../../../core/domain/entity/multimedia_item.dart';

/// Infer the MIME from the filename, not a signature, fragment or hostname.
/// Keep the original URL intact for the native subtitle binding.
String externalSubtitleMimeType(String url) {
  final query = url.indexOf('?');
  final fragment = url.indexOf('#');
  var pathEnd = url.length;
  if (query >= 0) pathEnd = query;
  if (fragment >= 0 && fragment < pathEnd) pathEnd = fragment;

  final scheme = url.indexOf('://');
  final authority = url.startsWith('//')
      ? 2
      : (scheme >= 0 && scheme < pathEnd ? scheme + 3 : null);
  if (authority != null) {
    final pathStart = url.indexOf('/', authority);
    if (pathStart < 0 || pathStart >= pathEnd) return 'application/x-subrip';
  }

  final offset = pathEnd - 4;
  final isWebVtt =
      offset >= 0 &&
      url.codeUnitAt(offset) == 0x2e &&
      (url.codeUnitAt(offset + 1) | 0x20) == 0x76 &&
      (url.codeUnitAt(offset + 2) | 0x20) == 0x74 &&
      (url.codeUnitAt(offset + 3) | 0x20) == 0x74;
  return isWebVtt ? 'text/vtt' : 'application/x-subrip';
}

/// First URL wins, retaining its original label and language.
List<SubtitleFile> deduplicateExternalSubtitles(List<SubtitleFile>? subtitles) {
  if (subtitles == null || subtitles.isEmpty) return const [];
  if (subtitles.length == 1) return [subtitles.first];

  final merged = <SubtitleFile>[];
  final seenUrls = <String>{};
  for (final subtitle in subtitles) {
    if (seenUrls.add(subtitle.url)) merged.add(subtitle);
  }
  return merged;
}


/// Keep one recently opened subtitle inventory. Provider lists can be
/// growable, so verify their ordered entry identities before a cache hit.
class PlaybackExternalSubtitleInventory {
  List<SubtitleFile>? _input;
  List<SubtitleFile> _snapshot = const [];
  List<SubtitleFile> _projected = const [];

  void clear() {
    _input = null;
    _snapshot = const [];
    _projected = const [];
  }

  List<SubtitleFile> project(List<SubtitleFile>? input) {
    if (input == null || input.isEmpty) {
      clear();
      return const [];
    }
    if (input.length == 1) {
      final subtitle = input.single;
      if (_snapshot.length == 1 && identical(_snapshot.single, subtitle)) {
        return _projected;
      }
      // A repeated source switch with one subtitle needs neither a retained
      // input list nor a second copy: the immutable output is the snapshot.
      _input = null;
      _snapshot = _projected = List<SubtitleFile>.unmodifiable([subtitle]);
      return _projected;
    }

    if (identical(input, _input) && input.length == _snapshot.length) {
      var agrees = true;
      for (var index = 0; index < input.length; index++) {
        if (!identical(input[index], _snapshot[index])) {
          agrees = false;
          break;
        }
      }
      if (agrees) return _projected;
    }

    _input = input;
    _snapshot = List<SubtitleFile>.of(input, growable: false);
    _projected = List<SubtitleFile>.unmodifiable(
      deduplicateExternalSubtitles(_snapshot),
    );
    return _projected;
  }
}
