import 'package:video_view/video_view.dart' show SubtitleTrackConfig;

import '../../../core/domain/entity/multimedia_item.dart';
import 'playback_subtitle_format.dart';

/// Builds the player-facing list while preserving the original track order.
List<SubtitleTrackConfig> buildNativeSubtitleConfigs(
  List<SubtitleFile> subtitles,
) {
  return [for (final subtitle in subtitles) _nativeSubtitleConfig(subtitle)];
}

SubtitleTrackConfig _nativeSubtitleConfig(SubtitleFile subtitle) {
  final uri = subtitle.url;
  return SubtitleTrackConfig(
    uri: uri,
    mimeType: externalSubtitleMimeType(uri),
    // Native language fallback applies only to a missing value, not "".
    language: subtitle.lang ?? 'und',
  );
}
