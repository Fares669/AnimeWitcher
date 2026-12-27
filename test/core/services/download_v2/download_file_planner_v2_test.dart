import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/download_file_planner_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/manga_chapter_manifest_v2.dart';
import 'package:animewitcher/core/utils/episode_label.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

void main() {
  test('new manga chapter folder contains only its readable number', () async {
    final temp = await _useTestDownloads();
    final destination = await mangaChapterDestinationDirectoryV2(
      MultimediaItem(title: 'Example', url: '/manga', posterUrl: ''),
      const MangaChapter(
        id: 'c357',
        mangaId: 'm1',
        url: '/chapter',
        name: 'Chapter 357',
        number: 357,
      ),
    );
    expect(destination, p.join(temp.path, 'manga', 'Example', 'الفصل 357'));
  });

  for (final occupation in [
    'foreign manifest',
    'user file',
    'file',
    'symlink',
    'title symlink',
  ]) {
    test(
      'readable manga destination refuses $occupation without changing it',
      () async {
        if (Platform.isWindows && occupation.contains('symlink')) return;
        final temp = await _useTestDownloads();
        final title = Directory(p.join(temp.path, 'manga', 'Example'));
        final target = Directory(p.join(title.path, 'الفصل 357'));
        final outside = Directory(p.join(temp.path, 'outside'));
        await outside.create();
        await File(p.join(outside.path, 'keep')).writeAsString('keep');
        if (occupation == 'file') {
          await title.create(recursive: true);
          await File(target.path).writeAsString('keep');
        } else if (occupation == 'symlink') {
          await title.create(recursive: true);
          await Link(target.path).create(outside.path);
        } else if (occupation == 'title symlink') {
          await title.parent.create(recursive: true);
          await Link(title.path).create(outside.path);
        } else {
          await target.create(recursive: true);
          if (occupation == 'foreign manifest') {
            await MangaChapterManifestV2(
              version: 1,
              mangaId: 'other',
              chapterId: 'other',
              pageCount: 1,
              completedIndexes: {},
              isComplete: false,
            ).writeTo(target);
          } else {
            await File(p.join(target.path, 'notes.txt')).writeAsString('keep');
          }
        }
        await expectLater(
          mangaChapterDestinationDirectoryV2(
            MultimediaItem(title: 'Example', url: '/manga', posterUrl: ''),
            const MangaChapter(
              id: 'c357',
              mangaId: 'm1',
              url: '/chapter',
              name: 'Chapter 357',
              number: 357,
            ),
          ),
          throwsStateError,
        );
        expect(await File(p.join(outside.path, 'keep')).readAsString(), 'keep');
        if (occupation == 'file')
          expect(await File(target.path).readAsString(), 'keep');
        if (occupation == 'user file')
          expect(
            await File(p.join(target.path, 'notes.txt')).readAsString(),
            'keep',
          );
      },
    );
  }

  test(
    'modern hashed chapter remains discoverable under sanitized title',
    () async {
      final temp = await _useTestDownloads();
      const chapter = MangaChapter(
        id: 'c357',
        mangaId: 'm1',
        url: '/chapter',
        name: 'Chapter',
        number: 357,
      );
      final suffix = logicalDownloadIdForMangaChapter(
        mangaId: 'm1',
        chapterId: 'c357',
      ).value.substring(6, 18);
      final oldPath = p.join(temp.path, 'manga', '_CON', 'الفصل 357-$suffix');
      await MangaChapterManifestV2(
        version: 1,
        mangaId: 'm1',
        chapterId: 'c357',
        pageCount: 1,
        completedIndexes: {},
        isComplete: false,
      ).writeTo(Directory(oldPath));
      expect(
        await mangaChapterDestinationDirectoryV2(
          MultimediaItem(title: 'CON', url: '/manga', posterUrl: ''),
          chapter,
        ),
        oldPath,
      );
    },
  );

  test('planned episode leaf preserves exact name without hash suffix', () async {
    await _useTestDownloads();
    final title = MultimediaItem(title: 'Example', url: '/anime', posterUrl: '');
    const id = DownloadLogicalId('dl_123456789012abcdefghijklmnopqrst');
    final fixtures = <String>[
      '[Group] Show - 01 (1080p).mkv',
      '${'面' * 78}😀.mp4',
      '${'ب' * 111}A😀tail.mp4',
      'literal\uFFFDtext.mp4',
      'broken${String.fromCharCode(0xd800)}text.mp4',
    ];
    for (final source in fixtures) {
      final destination = await downloadDestinationPathV2(
        title,
        filename: source,
        logicalId: id,
      );
      expect(p.basename(destination), source);
    }
  });

  test('episode collision adds Gopeed-style (1), (2) suffixes and bounds UTF-8', () async {
    final temp = await _useTestDownloads();
    final title = MultimediaItem(title: 'Example', url: '/anime', posterUrl: '');
    const id = DownloadLogicalId('dl_123456789012abcdefghijklmnopqrst');

    final first = await downloadDestinationPathV2(
      title,
      filename: 'episode.mp4',
      logicalId: id,
    );
    expect(p.basename(first), 'episode.mp4');

    // Disk collision produces "episode (1).mp4".
    await File(first).create(recursive: true);
    final second = await downloadDestinationPathV2(
      title,
      filename: 'episode.mp4',
      logicalId: const DownloadLogicalId('dl_999999999999abcdefghijklmnopqrst'),
    );
    expect(p.basename(second), 'episode (1).mp4');

    // Occupied-path reservation (before file hits disk) produces "episode (2).mp4".
    final third = await downloadDestinationPathV2(
      title,
      filename: 'episode.mp4',
      logicalId: const DownloadLogicalId('dl_888888888888abcdefghijklmnopqrst'),
      occupiedPaths: <String>[second],
    );
    expect(p.basename(third), 'episode (2).mp4');

    // Collision suffix trims on UTF-8 rune boundaries to stay within 255 bytes.
    final maxEmojiName = '${'😀' * 62}.mp4'; // 248 + 4 = 252 bytes
    final longFirst = await downloadDestinationPathV2(
      title,
      filename: maxEmojiName,
      logicalId: id,
    );
    expect(p.basename(longFirst), maxEmojiName);
    final longSecond = await downloadDestinationPathV2(
      title,
      filename: maxEmojiName,
      logicalId: const DownloadLogicalId('dl_777777777777abcdefghijklmnopqrst'),
      occupiedPaths: <String>[longFirst],
    );
    expect(utf8.encode(p.basename(longSecond)).length, lessThanOrEqualTo(255));
    expect(p.basename(longSecond), endsWith(' (1).mp4'));
    expect(p.basename(longSecond).runes, isNot(contains(0xfffd)));
    expect(p.isWithin(p.join(temp.path, 'anime'), longSecond), isTrue);
  });

  test('planned bounded episode base keeps visible uncommon quality and matches identity', () async {
    await _useTestDownloads();
    final title = List<String>.filled(100, '🧙').join();
    final base = sanitizeDownloadFileName(
      formatEpisodeFileName(episode: 12, serverName: 'الحلقة 12', title: title),
    );
    final destination = await downloadDestinationPathV2(
      MultimediaItem(title: 'Example', url: '/anime', posterUrl: ''),
      filename:
          '${formatEpisodeDownloadFileName(episode: 12, serverName: 'الحلقة 12', title: title, quality: '1234p')}.mp4',
    );
    expect(p.basename(destination), '$base (1234p).mp4');
    expect(utf8.encode(p.basename(destination)).length, lessThanOrEqualTo(212));
    expect(
      isDownloadedEpisodeFileName(
        p.basename(destination),
        12,
        serverName: 'الحلقة 12',
        title: title,
      ),
      isTrue,
    );
    expect(
      isDownloadedEpisodeFileName(
        p.basename(destination),
        13,
        serverName: 'الحلقة 13',
        title: title,
      ),
      isFalse,
    );
  });

  for (final title in <String>['.', '..', '...', '', 'a/b', r'a\b']) {
    test(
      'anime title ${jsonEncode(title)} stays in a title folder below anime',
      () async {
        final temp = await _useTestDownloads();
        final destination = await downloadDestinationPathV2(
          MultimediaItem(title: title, url: '/anime', posterUrl: ''),
          filename: 'episode.mp4',
        );
        final mediaRoot = p.join(temp.path, 'anime');
        expect(
          p.isWithin(mediaRoot, p.normalize(p.dirname(destination))),
          isTrue,
        );
        expect(
          p.split(p.relative(p.normalize(destination), from: mediaRoot)),
          hasLength(2),
        );
        await Directory(p.dirname(destination)).create(recursive: true);
      },
    );

    test(
      'manga title ${jsonEncode(title)} stays in a title folder below manga',
      () async {
        final temp = await _useTestDownloads();
        final destination = await mangaChapterDestinationDirectoryV2(
          MultimediaItem(title: title, url: '/manga', posterUrl: ''),
          const MangaChapter(
            id: 'c1',
            mangaId: 'm1',
            url: '/chapter',
            name: '..',
          ),
        );
        final mediaRoot = p.join(temp.path, 'manga');
        expect(p.isWithin(mediaRoot, p.normalize(destination)), isTrue);
        expect(
          p.split(p.relative(p.normalize(destination), from: mediaRoot)),
          hasLength(2),
        );
        await Directory(destination).create(recursive: true);
      },
    );
  }

  for (final filename in <String>[
    '',
    '.',
    '..',
    '../outside.mp4',
    'nested/page.mp4',
    r'nested\page.mp4',
    '/outside.mp4',
    r'C:\outside.mp4',
    List<String>.filled(256, 'a').join(),
    List<String>.filled(128, 'ش').join(),
  ]) {
    test(
      'anime planner rejects non-leaf or oversized filename ${jsonEncode(filename)}',
      () async {
        await _useTestDownloads();
        await expectLater(
          downloadDestinationPathV2(
            MultimediaItem(title: 'Example', url: '/anime', posterUrl: ''),
            filename: filename,
          ),
          throwsArgumentError,
        );
      },
    );
  }

  test('Windows reserved titles create safe anime and manga folders', () async {
    await _useTestDownloads();
    final item = MultimediaItem(
      title: 'CON.jpg. ',
      url: '/media',
      posterUrl: '',
    );
    final anime = await downloadDestinationPathV2(
      item,
      filename: 'episode.mp4',
    );
    final manga = await mangaChapterDestinationDirectoryV2(
      item,
      const MangaChapter(id: 'c1', mangaId: 'm1', url: '/chapter', name: 'aux'),
    );
    expect(p.basename(p.dirname(anime)), '_CON.jpg');
    expect(p.basename(p.dirname(manga)), '_CON.jpg');
    expect(p.basename(manga), '_aux');
    await Directory(p.dirname(anime)).create(recursive: true);
    await Directory(manga).create(recursive: true);
  });

  test('anime planner accepts a 255-byte filename leaf', () async {
    final temp = await _useTestDownloads();
    final filename = '${List<String>.filled(251, 'a').join()}.mp4';
    final destination = await downloadDestinationPathV2(
      MultimediaItem(title: 'Example', url: '/anime', posterUrl: ''),
      filename: filename,
    );
    expect(p.basename(destination), filename);
    expect(p.isWithin(p.join(temp.path, 'anime'), destination), isTrue);
  });

  for (final title in <String>[
    List<String>.filled(128, 'ش').join(),
    List<String>.filled(100, '🧙').join(),
  ]) {
    test(
      'long Unicode title ${title.runes.first} creates bounded anime and manga folders',
      () async {
        final temp = await _useTestDownloads();
        final item = MultimediaItem(title: title, url: '/media', posterUrl: '');
        final animePath = await downloadDestinationPathV2(
          item,
          filename: 'episode.mp4',
        );
        final mangaPath = await mangaChapterDestinationDirectoryV2(
          item,
          const MangaChapter(
            id: 'long-label',
            mangaId: 'm1',
            url: '/chapter',
            name: 'Chapter',
          ),
        );
        for (final folder in <String>[
          p.dirname(animePath),
          p.dirname(mangaPath),
        ]) {
          final leaf = p.basename(folder);
          expect(utf8.encode(leaf).length, lessThanOrEqualTo(200));
          expect(leaf, matches(RegExp(r'-[a-f0-9]{12}$')));
          expect(leaf.runes, isNot(contains(0xfffd)));
          await Directory(folder).create(recursive: true);
        }
        expect(p.isWithin(p.join(temp.path, 'anime'), animePath), isTrue);
        expect(p.isWithin(p.join(temp.path, 'manga'), mangaPath), isTrue);
      },
    );
  }

  test(
    'long chapter label stays bounded without an extra identity suffix',
    () async {
      await _useTestDownloads();
      final name = 'A${List<String>.filled(100, '🧙').join()}';
      final manga = MultimediaItem(
        title: 'Example',
        url: '/manga',
        posterUrl: '',
      );
      final first = await mangaChapterDestinationDirectoryV2(
        manga,
        MangaChapter(id: 'first', mangaId: 'm1', url: '/first', name: name),
      );
      final second = await mangaChapterDestinationDirectoryV2(
        manga,
        MangaChapter(id: 'second', mangaId: 'm1', url: '/second', name: name),
      );
      expect(first, second);
      for (final destination in <String>[first, second]) {
        final leaf = p.basename(destination);
        expect(utf8.encode(leaf).length, lessThanOrEqualTo(213));
        expect(leaf.runes, isNot(contains(0xfffd)));
        expect(utf8.decode(utf8.encode(leaf)), leaf);
        expect(leaf, matches(RegExp(r'-[a-f0-9]{12}$')));
        await Directory(destination).create(recursive: true);
      }
    },
  );

  for (final oldTitle in <String>[
    'Foo.',
    List<String>.filled(110, 'ش').join(),
  ]) {
    for (final hasIdentitySuffix in <bool>[false, true]) {
      test(
        'matching manifest preserves old title ${oldTitle.runes.first} identity suffix $hasIdentitySuffix',
        () async {
          final temp = await _useTestDownloads();
          const chapter = MangaChapter(
            id: 'c1',
            mangaId: 'm1',
            url: '/chapter',
            name: 'Chapter',
          );
          final chapterName = hasIdentitySuffix
              ? 'Chapter-${logicalDownloadIdForMangaChapter(mangaId: 'm1', chapterId: 'c1').value.substring('manga_'.length, 'manga_'.length + 12)}'
              : 'Chapter';
          final oldPath = p.join(temp.path, 'manga', oldTitle, chapterName);
          await MangaChapterManifestV2(
            version: MangaChapterManifestV2.currentVersion,
            mangaId: 'm1',
            chapterId: 'c1',
            pageCount: 1,
            completedIndexes: const <int>{0},
            isComplete: true,
          ).writeTo(Directory(oldPath));
          final planned = await mangaChapterDestinationDirectoryV2(
            MultimediaItem(title: oldTitle, url: '/manga', posterUrl: ''),
            chapter,
          );
          expect(planned, oldPath);
          expect(
            p.isWithin(p.join(temp.path, 'manga'), p.normalize(planned)),
            isTrue,
          );
        },
      );
    }
  }

  test(
    'matching manifest keeps prior 90-unit identity-suffixed chapter directory',
    () async {
      final temp = await _useTestDownloads();
      final name = List<String>.filled(120, 'a').join();
      final chapter = MangaChapter(
        id: 'c1',
        mangaId: 'm1',
        url: '/chapter',
        name: name,
      );
      final suffix = logicalDownloadIdForMangaChapter(
        mangaId: 'm1',
        chapterId: 'c1',
      ).value.substring('manga_'.length, 'manga_'.length + 12);
      final oldPath = p.join(
        temp.path,
        'manga',
        'Example',
        '${name.substring(0, 90)}-$suffix',
      );
      final page = File(p.join(oldPath, '0001.webp'));
      await page.create(recursive: true);
      await page.writeAsBytes(<int>[1, 2, 3]);
      await MangaChapterManifestV2(
        version: MangaChapterManifestV2.currentVersion,
        mangaId: 'm1',
        chapterId: 'c1',
        pageCount: 1,
        completedIndexes: const <int>{0},
        isComplete: true,
      ).writeTo(Directory(oldPath));
      expect(
        await mangaChapterDestinationDirectoryV2(
          MultimediaItem(title: 'Example', url: '/manga', posterUrl: ''),
          chapter,
        ),
        oldPath,
      );
      expect(await page.readAsBytes(), <int>[1, 2, 3]);
    },
  );

  test(
    'historical split emoji chapter reuses its actual UTF-8 legacy directory',
    () async {
      final temp = await _useTestDownloads();
      final name = 'A${List<String>.filled(100, '🧙').join()}';
      final chapter = MangaChapter(
        id: 'c1',
        mangaId: 'm1',
        url: '/chapter',
        name: name,
      );
      final suffix = logicalDownloadIdForMangaChapter(
        mangaId: 'm1',
        chapterId: 'c1',
      ).value.substring('manga_'.length, 'manga_'.length + 12);
      final oldLeaf = '${name.substring(0, 90)}-$suffix';
      final oldRawPath = p.join(temp.path, 'manga', 'Example', oldLeaf);
      final actualPath = p.join(
        temp.path,
        'manga',
        'Example',
        utf8.decode(utf8.encode(oldLeaf)),
      );
      expect(oldRawPath, isNot(actualPath));
      expect(p.basename(actualPath).runes, contains(0xfffd));
      final page = File(p.join(actualPath, '0001.webp'));
      await page.create(recursive: true);
      await page.writeAsBytes(<int>[1, 2, 3], flush: true);
      await MangaChapterManifestV2(
        version: MangaChapterManifestV2.currentVersion,
        mangaId: 'm1',
        chapterId: 'c1',
        pageCount: 1,
        completedIndexes: const <int>{0},
        isComplete: true,
      ).writeTo(Directory(actualPath));
      expect(await Directory(actualPath).exists(), isTrue);
      final planned = await mangaChapterDestinationDirectoryV2(
        MultimediaItem(title: 'Example', url: '/manga', posterUrl: ''),
        chapter,
      );
      expect(planned, actualPath);
      expect(
        p.isWithin(p.join(temp.path, 'manga'), p.normalize(planned)),
        isTrue,
      );
      expect(await File(p.join(actualPath, '0001.webp')).readAsBytes(), <int>[
        1,
        2,
        3,
      ]);
    },
  );

  test(
    'legacy path lookup never adopts a dot-title manifest outside manga',
    () async {
      final temp = await _useTestDownloads();
      final unsafeLegacy = Directory(p.join(temp.path, 'Chapter'));
      await MangaChapterManifestV2(
        version: MangaChapterManifestV2.currentVersion,
        mangaId: 'm1',
        chapterId: 'c1',
        pageCount: 1,
        completedIndexes: const <int>{0},
        isComplete: true,
      ).writeTo(unsafeLegacy);
      final planned = await mangaChapterDestinationDirectoryV2(
        MultimediaItem(title: '..', url: '/manga', posterUrl: ''),
        const MangaChapter(
          id: 'c1',
          mangaId: 'm1',
          url: '/chapter',
          name: 'Chapter',
        ),
      );
      expect(planned, isNot(unsafeLegacy.path));
      expect(
        p.isWithin(p.join(temp.path, 'manga'), p.normalize(planned)),
        isTrue,
      );
    },
  );

  test(
    'chapters sharing a display number cannot reuse a foreign readable folder',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'aw-chapter-identity-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TestPaths(temp.path);
      addTearDown(() => PathProviderPlatform.instance = previous);

      final manga = MultimediaItem(
        title: 'Example',
        url: '/manga',
        posterUrl: '',
      );
      const first = MangaChapter(
        id: 'chapter-first',
        mangaId: 'm1',
        url: '/chapter/first',
        name: 'Chapter one',
        number: 1,
      );
      const second = MangaChapter(
        id: 'chapter-second',
        mangaId: 'm1',
        url: '/chapter/second',
        name: 'Chapter one alt',
        number: 1,
      );

      final firstPath = await mangaChapterDestinationDirectoryV2(manga, first);
      await MangaChapterManifestV2(
        version: 1,
        mangaId: 'm1',
        chapterId: first.id,
        pageCount: 1,
        completedIndexes: {},
        isComplete: false,
      ).writeTo(Directory(firstPath));
      await expectLater(
        mangaChapterDestinationDirectoryV2(manga, second),
        throwsStateError,
      );
      expect(p.basename(firstPath), 'الفصل 1');
      expect(
        (await MangaChapterManifestV2.readFrom(Directory(firstPath)))!
            .chapterId,
        first.id,
      );
    },
  );

  test('relative chapter placement resolves its current sandbox once', () async {
    if (Platform.isAndroid || Platform.isWindows) return;
    final sandbox = await Directory.systemTemp.createTemp('aw-relative-manga-');
    final replacement = await Directory.systemTemp.createTemp('aw-later-manga-');
    addTearDown(() => sandbox.delete(recursive: true));
    addTearDown(() => replacement.delete(recursive: true));
    final previous = PathProviderPlatform.instance;
    final paths = _RelativePaths(sandbox.path);
    PathProviderPlatform.instance = paths;
    addTearDown(() => PathProviderPlatform.instance = previous);
    final manga = MultimediaItem(title: 'Example', url: '/manga', posterUrl: '');
    const chapter = MangaChapter(
      id: 'one',
      mangaId: 'm1',
      url: '/chapter',
      name: 'Chapter 1',
      number: 1,
    );
    final target = p.join('Downloads', 'manga', 'Example', 'الفصل 1');
    expect(await mangaChapterDestinationDirectoryV2(manga, chapter), target);
    expect(paths.documentsCalls, 1, reason: 'fresh placement checks five paths');

    final existing = Directory(p.join(sandbox.path, target));
    await const MangaChapterManifestV2(
      version: 1,
      mangaId: 'm1',
      chapterId: 'one',
      pageCount: 1,
      completedIndexes: {},
      isComplete: false,
    ).writeTo(existing);
    expect(await mangaChapterDestinationDirectoryV2(manga, chapter), target);
    expect(paths.documentsCalls, 2, reason: 'resume checks the same relative path');

    await File(p.join(existing.path, 'user')).writeAsString('keep');
    paths.documents = replacement.path;
    expect(await mangaChapterDestinationDirectoryV2(manga, chapter), target);
    expect(paths.documentsCalls, 3, reason: 'never reuse across invocations');
    expect(await File(p.join(existing.path, 'user')).readAsString(), 'keep');
  });

  test('existing chapter manifest keeps its legacy destination', () async {
    final temp = await Directory.systemTemp.createTemp('aw-chapter-legacy-');
    addTearDown(() => temp.delete(recursive: true));
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(temp.path);
    addTearDown(() => PathProviderPlatform.instance = previous);

    final manga = MultimediaItem(
      title: 'Example',
      url: '/manga',
      posterUrl: '',
    );
    const chapter = MangaChapter(
      id: 'chapter-first',
      mangaId: 'm1',
      url: '/chapter/first',
      name: 'Chapter one',
      number: 1,
    );
    final oldPath = p.join(temp.path, 'manga', 'Example', 'الفصل 1');
    await MangaChapterManifestV2(
      version: MangaChapterManifestV2.currentVersion,
      mangaId: 'm1',
      chapterId: 'chapter-first',
      pageCount: 1,
      completedIndexes: const <int>{0},
      isComplete: true,
    ).writeTo(Directory(oldPath));

    expect(await mangaChapterDestinationDirectoryV2(manga, chapter), oldPath);
  });
}

final class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;

  @override
  Future<String?> getDownloadsPath() async => path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

final class _RelativePaths extends PathProviderPlatform {
  _RelativePaths(this.documents);
  String documents;
  int documentsCalls = 0;

  @override
  Future<String?> getDownloadsPath() async => 'Downloads';

  @override
  Future<String?> getApplicationDocumentsPath() async {
    documentsCalls++;
    return documents;
  }
}

Future<Directory> _useTestDownloads() async {
  final temp = await Directory.systemTemp.createTemp('aw-safe-planner-');
  addTearDown(() => temp.delete(recursive: true));
  final previous = PathProviderPlatform.instance;
  PathProviderPlatform.instance = _TestPaths(temp.path);
  addTearDown(() => PathProviderPlatform.instance = previous);
  return temp;
}
