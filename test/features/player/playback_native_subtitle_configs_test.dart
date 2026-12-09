import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/player/data/playback_native_subtitle_configs.dart';
import 'package:animewitcher/features/player/data/playback_subtitle_format.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:video_view/video_view.dart' show SubtitleTrackConfig;

class _Caption extends SubtitleFile {
  _Caption(String url, String? lang)
    : super(url: url, lang: lang, label: 'Fixture');
  int reads = 0;
  @override
  String get url {
    reads++;
    return super.url;
  }
}

void main() {
  test('native caption config reads one URI and preserves MIME, order, and language', () {
    final tracks = [
      for (var i = 0; i < 18; i++)
        _Caption(
          'https://caption.test/$i${['.vTt', '.srt', '.vtt?token=synthetic'][i % 3]}',
          [null, '', 'ar', 'ja'][i % 4],
        ),
    ];
    Iterable<SubtitleTrackConfig> baseline() => tracks.map(
      (track) => SubtitleTrackConfig(
        uri: track.url,
        mimeType: externalSubtitleMimeType(track.url),
        language: track.lang ?? 'und',
      ),
    );
    List<Map<String, Object>> payload(Iterable<SubtitleTrackConfig> values) =>
        values.map((value) => value.toMap()).toList();
    int reads() => tracks.fold(0, (total, track) => total + track.reads);

    final expected = payload(baseline());
    final stock = reads();
    for (final track in tracks) {
      track.reads = 0;
    }
    final actual = payload(buildNativeSubtitleConfigs(tracks));
    debugPrintSynchronously(
      'PLAYBACK0901_NATIVE_CAPTION_URI_READS $stock->${reads()}',
    );
    expect(actual, expected);
    expect(actual[0]['mimeType'], 'text/vtt');
    expect(actual[2]['mimeType'], 'application/x-subrip');
    expect(actual[0]['language'], 'und');
    expect(actual[1]['language'], '');
    expect(stock, 36);
    expect(reads(), 18);
  });
}
