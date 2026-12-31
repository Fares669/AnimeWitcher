import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart'
    show animeWitcherNativeProviderId;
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

// Exact pre-shortcut byte validator, including the decoded URI and the
// conflicting-mangaId gate. Keep this independent of the optimized helper.
String? _previousMangaPreviewId(MultimediaItem item) {
  final provider = item.provider?.trim();
  if (item.contentType != MultimediaContentType.manga ||
      (provider != animeWitcherNativeProviderId &&
          provider != 'AnimeWitcher')) {
    return null;
  }
  final uri = Uri.tryParse(item.url);
  if (uri == null ||
      !const {'https', 'http'}.contains(uri.scheme) ||
      !const {'animewitcher.com', 'www.animewitcher.com'}.contains(uri.host) ||
      uri.userInfo.isNotEmpty ||
      uri.hasPort ||
      uri.hasQuery ||
      uri.hasFragment) {
    return null;
  }
  try {
    final parts = uri.pathSegments;
    if (parts.length != 2 || parts.first != 'manga') return null;
    final id = parts.last;
    if (id.isEmpty ||
        id != id.trim() ||
        id == '.' ||
        id == '..' ||
        utf8.encode(id).length > 1500 ||
        RegExp(r'[/\\\x00-\x1f\x7f]').hasMatch(id)) {
      return null;
    }
    final syncedId = item.syncData?['mangaId']?.trim();
    if (syncedId != null && syncedId.isNotEmpty && syncedId != id) {
      return null;
    }
    return id;
  } on FormatException {
    return null;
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

    test('native manga preview ID UTF-8 byte limits and decoded URI guards stay exact', () {
      MultimediaItem item(
        String url, {
        String? provider = animeWitcherNativeProviderId,
        MultimediaContentType kind = MultimediaContentType.manga,
        Map<String, String>? syncData,
      }) => MultimediaItem(
        title: 'Fixture',
        url: url,
        posterUrl: '',
        provider: provider,
        contentType: kind,
        syncData: syncData,
      );
      String url(String id) =>
          'https://animewitcher.com/manga/${Uri.encodeComponent(id)}';

      // Include both sides of the 500-code-unit shortcut and of the old
      // byte limit. Supplementary characters occupy two UTF-16 code units.
      final boundaries = <String, bool>{
        'a' * 499: true,
        'a' * 500: true,
        'a' * 501: true,
        'a' * 1500: true,
        'a' * 1501: false,
        '漢' * 499: true,
        '漢' * 500: true,
        '漢' * 501: false,
        'é' * 750: true,
        'é' * 751: false,
        '😀' * 250: true,
        '😀' * 251: true,
        '😀' * 375: true,
        '😀' * 376: false,
        '${'漢' * 499}aé': true,
        '${'漢' * 499}éé': false,
        'مانجا 日本 😀': true,
        'literal%20sequence': true,
      };
      for (final entry in boundaries.entries) {
        final id = entry.key;
        final card = item(url(id), syncData: {'mangaId': id});
        final expected = entry.value ? id : null;
        expect(_previousMangaPreviewId(card), expected);
        expect(AnimeWitcherSyncIds.nativePreviewMangaId(card), expected,
          reason: '${id.length} code units / ${utf8.encode(id).length} bytes');
      }

      // A lone surrogate encodes as the three-byte replacement character.
      // Preserve whatever the old URI parser did with raw and malformed
      // escapes; no secondary decoder or new acceptance rule is introduced.
      Object? outcome(String? Function() read) {
        try {
          return read();
        } catch (error) {
          return (error.runtimeType, error.toString());
        }
      }
      final loneHigh = String.fromCharCode(0xd800);
      final loneLow = String.fromCharCode(0xdc00);
      for (final malformed in [loneHigh, loneLow]) {
        expect(utf8.encode(malformed * 500).length, 1500);
        expect(utf8.encode(malformed * 501).length, 1503);
        for (final count in [1, 500, 501]) {
          final card = item('https://animewitcher.com/manga/${malformed * count}');
          expect(outcome(() => AnimeWitcherSyncIds.nativePreviewMangaId(card)),
            outcome(() => _previousMangaPreviewId(card)));
        }
      }

      for (final raw in [
        '', 'https://animewitcher.com/manga/', 'manga/id',
        'https://animewitcher.com/manga/id/extra',
        'https://animewitcher.com/watch/id',
        'https://example.invalid/manga/id',
        'https://user@animewitcher.com/manga/id',
        'https://animewitcher.com:8443/manga/id',
        'https://animewitcher.com/manga/id?from=fixture',
        'https://animewitcher.com/manga/id#anchor',
        'https://animewitcher.com/manga/%20id%20',
        'https://animewitcher.com/manga/%2e',
        'https://animewitcher.com/manga/%2e%2e',
        'https://animewitcher.com/manga/a%2Fb',
        'https://animewitcher.com/manga/a%5Cb',
        'https://animewitcher.com/manga/a%00b',
        'https://animewitcher.com/manga/a%1fb',
        'https://animewitcher.com/manga/a%7fb',
        'https://animewitcher.com/manga/a%ED%A0%80b',
        'https://animewitcher.com/manga/a%FFb',
        'https://animewitcher.com/manga/a%E2%82b',
        'https://animewitcher.com/manga/a%zzb',
      ]) {
        final card = item(raw);
        expect(outcome(() => AnimeWitcherSyncIds.nativePreviewMangaId(card)),
          outcome(() => _previousMangaPreviewId(card)), reason: raw);
      }
      final good = url('id');
      final controls = <(MultimediaItem, String?)>[
        (item(good), 'id'),
        (item(good, provider: ' AnimeWitcher '), 'id'),
        (item('http://www.animewitcher.com/manga/id'), 'id'),
        (item(good, syncData: {'mangaId': ' id '}), 'id'),
        (item(good, syncData: {'mangaId': ' '}), 'id'),
        (item(good, syncData: {'mangaId': 'different'}), null),
        (item(good, provider: null), null),
        (item(good, provider: 'Local'), null),
        (item(good, provider: 'other'), null),
        (item(good, kind: MultimediaContentType.anime), null),
      ];
      for (final (card, expected) in controls) {
        expect(_previousMangaPreviewId(card), expected);
        expect(AnimeWitcherSyncIds.nativePreviewMangaId(card), expected);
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
