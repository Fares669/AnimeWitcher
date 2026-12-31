import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:crypto/crypto.dart';

void main() {
  test('logical id is stable for the same logical episode', () {
    final first = logicalDownloadIdFor(
      animeId: 'anilist:21',
      episodeKey: '12',
      variantKey: 'sub:1080p',
    );
    final second = logicalDownloadIdFor(
      animeId: 'anilist:21',
      episodeKey: '12',
      variantKey: 'sub:1080p',
    );

    expect(first, second);
    expect(first.value, isNotEmpty);
  });

  test('logical id changes when episode or variant changes', () {
    final base = logicalDownloadIdFor(
      animeId: 'anilist:21',
      episodeKey: '12',
      variantKey: 'sub:1080p',
    );
    final otherEpisode = logicalDownloadIdFor(
      animeId: 'anilist:21',
      episodeKey: '13',
      variantKey: 'sub:1080p',
    );
    final otherVariant = logicalDownloadIdFor(
      animeId: 'anilist:21',
      episodeKey: '12',
      variantKey: 'dub:1080p',
    );

    expect(base, isNot(otherEpisode));
    expect(base, isNot(otherVariant));
  });

  test(
    'task id is deterministic per generation and changes across generations',
    () {
      final logical = logicalDownloadIdFor(
        animeId: 'anilist:21',
        episodeKey: '12',
        variantKey: 'sub:1080p',
      );

      final generationOne = taskIdForGeneration(logical, 1);
      final generationOneAgain = taskIdForGeneration(logical, 1);
      final generationTwo = taskIdForGeneration(logical, 2);

      expect(generationOne, generationOneAgain);
      expect(generationOne, isNot(generationTwo));
      expect(generationOne, matches(RegExp(r'^[A-Za-z0-9_-]+$')));
    },
  );

  test('task id rejects non-positive generations', () {
    final logical = logicalDownloadIdFor(
      animeId: 'anilist:21',
      episodeKey: '12',
      variantKey: 'sub:1080p',
    );

    expect(() => taskIdForGeneration(logical, 0), throwsArgumentError);
    expect(() => taskIdForGeneration(logical, -1), throwsArgumentError);
  });

  test('manga logical id uses stable manga and chapter ids only', () {
    final first = logicalDownloadIdForMangaChapter(
      mangaId: 'manga-42',
      chapterId: '12.5',
    );
    final rotatedPageUrls = logicalDownloadIdForMangaChapter(
      mangaId: 'manga-42',
      chapterId: '12.5',
    );
    final nextChapter = logicalDownloadIdForMangaChapter(
      mangaId: 'manga-42',
      chapterId: '13',
    );

    expect(first, rotatedPageUrls);
    expect(first, isNot(nextChapter));
    expect(first.value, startsWith('manga_'));
  });

  test(
    'generated task parser preserves exact parents and zero-based manga pages',
    () {
      final video = logicalDownloadIdFor(
        animeId: 'a',
        episodeKey: 'e',
        variantKey: 'sub',
      );
      final manga = logicalDownloadIdForMangaChapter(
        mangaId: 'm',
        chapterId: 'c',
      );
      expect(parseDownloadTaskIdentityV2(taskIdForGeneration(video, 3)), (
        logicalId: video,
        generation: 3,
        pageIndex: null,
      ));
      expect(parseDownloadTaskIdentityV2(taskIdForGeneration(manga, 7)), (
        logicalId: manga,
        generation: 7,
        pageIndex: null,
      ));
      expect(
        parseDownloadTaskIdentityV2('${taskIdForGeneration(manga, 7)}_p0001'),
        (logicalId: manga, generation: 7, pageIndex: 0),
      );
      expect(
        parseDownloadTaskIdentityV2('${taskIdForGeneration(manga, 7)}_p12345'),
        (logicalId: manga, generation: 7, pageIndex: 12344),
      );
    },
  );

  test('generated task parser still rejects malformed ownership IDs', () {
    final video = 'aw_v2_dl_${'a' * 32}';
    final manga = 'aw_v2_manga_${'b' * 32}';
    for (final id in [
      '${video}_g0',
      '${video}_g1_p0001',
      '${manga}_g7_p0000',
      '${manga}_g7_p001',
      '${manga}_g07',
      '${manga}_g${'9' * 25}',
      '${manga}_g5_p${'9' * 25}',
      '${manga}_g7_x',
    ]) {
      expect(parseDownloadTaskIdentityV2(id), isNull, reason: id);
    }
  });

  test('provider scopes isolate native, witanime, and anime3rb identities', () {
    expect(downloadProviderScopeV2(null), isNull);
    expect(downloadProviderScopeV2('com.fares669.animewitcher.native'), isNull);
    final witanimeScope = downloadProviderScopeV2('witanime');
    final anime3rbScope = downloadProviderScopeV2('anime3rb');
    expect(witanimeScope, isNotNull);
    expect(anime3rbScope, isNotNull);
    expect(anime3rbScope, isNot(witanimeScope));

    final nativeId = logicalDownloadIdFor(
      animeId: 'one-piece',
      episodeKey: '1180',
      variantKey: 'sub:1080p',
    );
    final witanimeId = logicalDownloadIdFor(
      animeId: 'one-piece',
      episodeKey: '1180',
      variantKey: 'sub:1080p',
      providerId: 'witanime',
    );
    final anime3rbId = logicalDownloadIdFor(
      animeId: 'one-piece',
      episodeKey: '1180',
      variantKey: 'sub:1080p',
      providerId: 'anime3rb',
    );
    expect({nativeId, witanimeId, anime3rbId}, hasLength(3));
  });

  test('built-in provider scope reuse keeps exact legacy SHA and logical IDs', () {
    String digest(String value) => sha256.convert(utf8.encode(value)).toString();
    String? oldScope(String? raw) {
      final id = raw?.trim() ?? '';
      if (id.isEmpty || id == 'com.fares669.animewitcher.native' ||
          id == 'AnimeWitcher' || id == 'Local' || id == 'Remote') {
        return null;
      }
      return digest(id);
    }
    const providers = <String?>[
      null, '', '   ', 'com.fares669.animewitcher.native', ' AnimeWitcher ',
      'Local', 'Remote', 'witanime', 'anime3rb', ' witanime ', '\tanime3rb\n',
      'Witanime', 'ANIME3RB', 'witanime-custom', 'anime3rb-custom',
      'local', ' remote-provider ', 'مزود آخر', '🌙-provider',
      'witanime\u001funknown',
    ];
    const animeId = ' sample / title ';
    const episodeKey = ' ep:07 ';
    const variantKey = ' sub|1080p ';
    for (final provider in providers) {
      final scope = oldScope(provider);
      expect(downloadProviderScopeV2(provider), scope, reason: provider);
      final canonical = scope == null
          ? [animeId.trim(), episodeKey.trim(), variantKey.trim()].join('\u001f')
          : jsonEncode(['provider', scope, animeId.trim(), episodeKey.trim(), variantKey.trim()]);
      final expected = 'dl_${digest(canonical).substring(0, 32)}';
      expect(logicalDownloadIdFor(animeId: animeId, episodeKey: episodeKey,
        variantKey: variantKey, providerId: provider).value, expected, reason: provider);
    }
    expect(downloadProviderScopeV2('witanime'),
      'caeffbfd5b24e2e5f6e8722016262d16283572acf0a991be2be52be3100c70b6');
    expect(downloadProviderScopeV2('anime3rb'),
      '99b036b0c265d63d13d5bad84b7251b42bd4f8343fb6cccd4de60979b6f39a88');
  });

  test('generated task parser rejects malformed IDs without broad prefix ownership', () {
    final manga = taskIdForGeneration(
      logicalDownloadIdForMangaChapter(mangaId: 'm', chapterId: 'c'),
      1,
    );
    final video = taskIdForGeneration(
      logicalDownloadIdFor(animeId: 'a', episodeKey: 'e', variantKey: 'sub'),
      1,
    );
    for (final id in [
      'unrelated',
      'prefix_$manga',
      '${manga}_suffix',
      '${manga}_p0000',
      '${manga}_p001',
      '${manga}_p0001_extra',
      '${video}_p0001',
      manga.replaceFirst('_g1', '_g0'),
      manga.replaceFirst('_g1', '_g-1'),
      manga.replaceFirst('_g1', '_g01'),
      manga.toUpperCase(),
      manga.replaceFirst('_g1', '_g99999999999999999999999999999999999'),
    ]) {
      expect(parseDownloadTaskIdentityV2(id), isNull, reason: id);
    }
  });
}
