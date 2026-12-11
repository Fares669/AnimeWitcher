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

  test('989 signed WebVTT is bound with the MIME of its path', () {
    const raw = 'https://caption.test/episode.VtT?token=synthetic%2Fvalue';
    final value = buildNativeSubtitleConfigs([SubtitleFile(url: raw, label: 'Fixture')]).single;
    expect(value.toMap()['uri'], raw);
    expect(value.toMap()['mimeType'], 'text/vtt');
  });

  test('990 fragment leaves the WebVTT track format unchanged', () {
    const raw = 'https://caption.test/scene.vtt#captions';
    final value = buildNativeSubtitleConfigs([SubtitleFile(url: raw, label: 'Fixture')]).single;
    expect(value.toMap()['uri'], raw);
    expect(value.toMap()['mimeType'], 'text/vtt');
  });

  test('991 query and fragment never supply an unrelated caption extension', () {
    const raw = [
      'https://caption.test/scene.srt?next=https://fixture.test/teaser.vtt',
      'https://caption.test/generated#notes.vtt',
    ];
    final options = buildNativeSubtitleConfigs([
      for (final url in raw) SubtitleFile(url: url, label: 'Fixture'),
    ]);
    expect(options.map((option) => option.toMap()['mimeType']), [
      'application/x-subrip',
      'application/x-subrip',
    ]);
  });

  test('992 a host ending in .vtt does not invent a caption filename', () {
    final options = buildNativeSubtitleConfigs([
      SubtitleFile(url: 'https://captions.vtt', label: 'Fixture'),
      SubtitleFile(url: '//captions.vtt', label: 'Fixture'),
    ]);
    expect(options.map((option) => option.toMap()['mimeType']), [
      'application/x-subrip',
      'application/x-subrip',
    ]);
  });

  test('993 bindings retain original signed strings and track language order', () {
    const arabic = 'https://caption.test/scenes.srt?sig=z%2Ba&x=2';
    const japanese = 'https://caption.test/scenes.srt?sig=Z%2BA&x=1';
    final options = buildNativeSubtitleConfigs([
      SubtitleFile(url: arabic, label: 'Arabic', lang: 'ar'),
      SubtitleFile(url: japanese, label: 'Japanese', lang: 'ja'),
    ]);
    expect(options.map((option) => option.toMap()['uri']), [arabic, japanese]);
    expect(options.map((option) => option.toMap()['language']), ['ar', 'ja']);
  });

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
    expect(actual[2]['mimeType'], 'text/vtt');
    expect(actual[0]['language'], 'und');
    expect(actual[1]['language'], '');
    expect(stock, 36);
    expect(reads(), 18);
  });
}
