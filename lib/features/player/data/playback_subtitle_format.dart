import '../../../core/domain/entity/multimedia_item.dart';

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
    if (input == null || input.length <= 1) {
      clear();
      return deduplicateExternalSubtitles(input);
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
