import 'package:flutter_test/flutter_test.dart';
import 'package:animewitcher/core/account/animewitcher_sync_ids.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/utils/safe_uri.dart';

String? _previousEpisodeId(String rawUrl) {
  final parts = rawUrl.trim().split('|');
  if (parts.length < 2) return null;
  final encoded = parts.sublist(1).join('|').trim();
  if (encoded.isEmpty) return null;
  try {
    final decoded = safeDecodeUriComponent(encoded).trim();
    return decoded.isEmpty ? null : decoded;
  } catch (_) {
    return encoded;
  }
}

void main() {
  group('AnimeWitcherSyncIds', () {
    test('round-trips anime document IDs through provider URLs', () {
      const animeId = 'black clover/season-2';
      final url = AnimeWitcherSyncIds.mainUrl(animeId);

      expect(
        AnimeWitcherSyncIds.animeIdFromUrl(url),
        animeId,
      );
    });

    test('accepts the www AnimeWitcher host and ignores query values', () {
      expect(
        AnimeWitcherSyncIds.animeIdFromUrl(
          'https://www.animewitcher.com/watch/one_piece?from=home',
        ),
        'one_piece',
      );
    });

    test('rejects non-AnimeWitcher media URLs', () {
      expect(
        AnimeWitcherSyncIds.animeIdFromUrl(
          'https://example.com/watch/one_piece',
        ),
        isNull,
      );
    });

    test('preview IDs require a native catalogue title and one safe ID', () {
      MultimediaItem item(
        String url, {
        String provider = 'com.fares669.animewitcher.native',
        MultimediaContentType type = MultimediaContentType.anime,
      }) => MultimediaItem(
        title: 'Fixture',
        url: url,
        posterUrl: '',
        provider: provider,
        contentType: type,
      );

      const valid = 'https://animewitcher.com/watch/one%20piece';
      expect(
        AnimeWitcherSyncIds.nativePreviewAnimeId(item(valid)),
        'one piece',
      );
      for (final target in [
        item(valid, provider: 'Local'),
        item(valid, provider: 'third-party'),
        item(valid, type: MultimediaContentType.manga),
        item('https://example.test/watch/one_piece'),
        item('https://animewitcher.com/watch/show/episode'),
        item('https://animewitcher.com/watch/a%2Fb'),
        item('https://animewitcher.com/watch/%20..%20'),
        item('https://user@animewitcher.com/watch/one_piece'),
      ]) {
        expect(
          AnimeWitcherSyncIds.nativePreviewAnimeId(target),
          isNull,
          reason: target.url,
        );
      }
    });

    test('round-trips encoded episode document IDs', () {
      const animeId = 'one_piece';
      const episodeId = 'episode/1159 عربي';
      final url = AnimeWitcherSyncIds.episodeUrl(animeId, episodeId);

      expect(AnimeWitcherSyncIds.episodeIdFromUrl(url), episodeId);
    });

    test('round-trips Unicode and malformed percent signs safely', () {
      const animeIds = <String>[
        'Isekai Maou to Shoukan Shoujo no Dorei Majutsu Ω',
        '100% Yuusha',
        'broken%zzname',
        'literal%20name',
        'أنمي 日本 😀 ? # / |',
      ];

      for (final animeId in animeIds) {
        final url = AnimeWitcherSyncIds.mainUrl(animeId);
        expect(Uri.tryParse(url), isNotNull, reason: animeId);
        expect(
          AnimeWitcherSyncIds.animeIdFromUrl(url),
          animeId,
          reason: animeId,
        );
      }
    });

    test('round-trips special characters in episode IDs safely', () {
      const animeId = 'Isekai Maou Ω 100%';
      const episodeId = 'حلقة 01 %zz 😀 / ? # |';
      final url = AnimeWitcherSyncIds.episodeUrl(animeId, episodeId);

      expect(AnimeWitcherSyncIds.episodeIdFromUrl(url), episodeId);
    });

    test('returns null for a non-provider episode URL', () {
      expect(
        AnimeWitcherSyncIds.episodeIdFromUrl('https://cdn.test/video.mp4'),
        isNull,
      );
    });

    test('first-delimiter extraction preserves the complete previous ID decoder', () {
      final inputs = <String>[
        '', ' ', '|', '||', '|||', 'a|', 'a||', '|one', 'a| |',
        'a|one|two|', 'a||one||two||', '|a|b|', ' a |  one  | two \t',
        'a|%20', 'a|%2520', 'a|%7C', 'a|%7C%7C', 'a|100%',
        'a|bad%zz|next', 'a|%FF', 'a|%00', 'a|%C0%AF',
        'a|%E2%98%83|☃', 'a|حلقة 😀 | 日本',
        'a|literal%20%zz|trailing|', 'a|+%2B', 'a|/?#',
        'a|\uFEFFone\uFEFF ',
        'a|${String.fromCharCode(0xd800)}|tail',
        'https://cdn.example.invalid/video.mp4',
      ];
      const atoms = ['', '|', 'x', ' ', '\t', '%7C', '%zz', 'عربي', '😀'];
      for (final first in atoms) {
        for (final second in atoms) {
          for (final third in atoms) {
            inputs.add('$first|$second|$third');
          }
        }
      }
      for (final input in inputs) {
        expect(AnimeWitcherSyncIds.episodeIdFromUrl(input),
          _previousEpisodeId(input), reason: input);
      }
    });
  });
}
