import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_page_cache.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

final class _ReadAudit extends IOOverrides {
  int existsCalls = 0;
  int loaded = 0;
  int loadedBytes = 0;
  @override
  File createFile(String path) {
    final real = super.createFile(path);
    return path.endsWith('.json') ? _AuditedFile(real, this) : real;
  }
}

class _AuditedFile implements File {
  _AuditedFile(this.real, this.audit);
  final File real;
  final _ReadAudit audit;
  @override
  String get path => real.path;
  @override
  Future<bool> exists() {
    audit.existsCalls++;
    return real.exists();
  }

  @override
  Future<Uint8List> readAsBytes() async {
    audit.loaded++;
    final bytes = await real.readAsBytes();
    audit.loadedBytes += bytes.length;
    return bytes;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('cold large cache uses bounded worker staging on its first open', () async {
    const stock = bool.fromEnvironment('CYCLE28_COLD_CACHE_BASELINE');
    const boundary = 64 * 1024;
    final folder = await Directory.systemTemp.createTemp('reader-cold-worker-');
    final writer = MangaReaderPageCache(cacheDirectory: folder);
    final other = MangaReaderPageCache(cacheDirectory: folder);
    addTearDown(() async {
      await Future.wait([writer.waitForMaintenance(), other.waitForMaintenance()]);
      await folder.delete(recursive: true);
    });
    const chapter = MangaChapter(id: 'cold-large', mangaId: 'm', url: 'fixture:cold', name: 'Cold');
    final pages = [
      for (var i = 0; i < 130; i++)
        MangaPage(index: i, imageUrl: 'https://fixture.test/雪/$i', headers: {
          'Referer': chapter.url,
          'x-fixture': '${'雪📚' * 450}-$i',
        }),
    ];
    String digest(List<MangaPage> values) => sha256.convert(utf8.encode(jsonEncode([
      for (final page in values)
        {'index': page.index, 'imageUrl': page.imageUrl, 'headers': page.headers},
    ]))).toString();
    final hash = digest(pages);
    MangaReaderPageCache cold([List<int>? staging]) => MangaReaderPageCache(
      cacheDirectory: folder,
      debugOnWorkerStagingBytes: staging == null ? null : staging.add,
    );
    Future<void> expectHash(MangaReaderPageCache reader, String expected) async {
      final actual = await reader.get(chapter.mangaId, chapter);
      expect(actual, isNotNull);
      final loaded = actual!;
      expect(digest(loaded), expected);
      expect(() => loaded.clear(), throwsUnsupportedError);
    }
    await writer.put(chapter.mangaId, chapter, pages);
    await writer.waitForMaintenance();
    final file = await folder.list().single as File;
    final largeBytes = await file.length();
    expect(largeBytes, greaterThan(4 * boundary));

    final audit = _ReadAudit();
    final overrideTrace = <int>[];
    final overridden = cold(overrideTrace);
    await IOOverrides.runWithIOOverrides(() async {
      await expectHash(overridden, hash);
    }, audit);
    expect(audit.existsCalls, 1);
    expect(audit.loaded, 1);
    expect(audit.loadedBytes, largeBytes);
    expect(overrideTrace, isEmpty);

    expect(IOOverrides.current, isNull);
    final trace = <int>[];
    final reader = cold(trace);
    final stockRead = stock ? _ReadAudit() : null;
    if (stockRead != null) {
      await IOOverrides.runWithIOOverrides(() async {
        await expectHash(reader, hash);
      }, stockRead);
      expect(stockRead.existsCalls, 1);
      expect(stockRead.loaded, 1);
      expect(stockRead.loadedBytes, largeBytes);
    } else {
      await expectHash(reader, hash);
    }
    final first = List<int>.of(trace);
    expect(first, stock ? isEmpty : [boundary]);
    await expectHash(reader, hash);
    expect(trace, stock ? [boundary] : [boundary, boundary]);
    // ignore: avoid_print
    print('CYCLE28_COLD_CACHE manifest=$largeBytes audited_legacy_reader_bytes=${audit.loadedBytes} stock_reader_bytes=${stockRead?.loadedBytes} first_direct_worker_staging=$first pages_sha256=$hash');

    final replacement = [
      for (final page in pages) MangaPage(index: page.index, imageUrl: '${page.imageUrl}?rev=2', headers: page.headers),
    ];
    final replacementHash = digest(replacement);
    final publishing = other.put(chapter.mangaId, chapter, replacement);
    final samples = await Future.wait([
      for (var i = 0; i < 4; i++) cold().get(chapter.mangaId, chapter),
    ]);
    await publishing;
    await other.waitForMaintenance();
    for (final sample in samples) {
      expect(sample, isNotNull);
      expect(digest(sample!), anyOf(hash, replacementHash));
    }
    await expectHash(cold(), replacementHash);
    final good = await file.readAsBytes();

    if (Platform.isLinux || Platform.isMacOS) {
      final target = await file.rename('${folder.path}/linked-manifest.bin');
      final link = await Link(file.path).create(target.path);
      final linkTrace = <int>[];
      await expectHash(cold(linkTrace), replacementHash);
      expect(linkTrace, stock ? isEmpty : [boundary]);
      await target.delete();
      final dangling = cold();
      expect(await dangling.get(chapter.mangaId, chapter), isNull);
      await link.delete();
      await file.writeAsBytes(good);
      await expectHash(dangling, replacementHash);
      try {
        expect((await Process.run('chmod', ['000', file.path])).exitCode, 0);
        bool readable;
        try {
          await file.readAsBytes();
          readable = true;
        } on FileSystemException {
          readable = false;
        }
        final result = await cold().get(chapter.mangaId, chapter);
        if (readable) {
          expect(result, isNotNull);
          expect(digest(result!), replacementHash);
        } else {
          expect(result, isNull);
        }
      } finally {
        expect((await Process.run('chmod', ['600', file.path])).exitCode, 0);
      }
    }

    final repairing = cold();
    await file.writeAsBytes([...good, 0xff]);
    expect(await repairing.get(chapter.mangaId, chapter), isNull);
    await file.writeAsBytes([...good, ...utf8.encode('{}')]);
    expect(await repairing.get(chapter.mangaId, chapter), isNull);
    final expired = jsonDecode(utf8.decode(good)) as Map<String, dynamic>;
    expired['timestamp'] = DateTime.now().subtract(const Duration(minutes: 6)).millisecondsSinceEpoch;
    await file.writeAsString(jsonEncode(expired));
    expect(await repairing.get(chapter.mangaId, chapter), isNull);
    await file.delete();
    expect(await repairing.get(chapter.mangaId, chapter), isNull);
    final directoryAtPath = await Directory(file.path).create();
    expect(await repairing.get(chapter.mangaId, chapter), isNull);
    await directoryAtPath.delete();
    await file.writeAsBytes(good);
    await expectHash(repairing, replacementHash);

    final transitionTrace = <int>[];
    final transition = cold(transitionTrace);
    await expectHash(transition, replacementHash);
    final beforeSmall = transitionTrace.length;
    const small = [MangaPage(index: 7, imageUrl: 'fixture:small')];
    final smallHash = digest(small);
    await other.put(chapter.mangaId, chapter, small);
    await other.waitForMaintenance();
    await expectHash(transition, smallHash);
    expect(transitionTrace.length, beforeSmall + 1);
    await expectHash(transition, smallHash);
    expect(transitionTrace.length, beforeSmall + 1);
    final smallTrace = <int>[];
    await expectHash(cold(smallTrace), smallHash);
    expect(smallTrace, isEmpty);
  });

  test('reader C791: expired signed page addresses never return from an otherwise valid saved list', () async {
    final folder = await Directory.systemTemp.createTemp(
      'reader-expired-token-',
    );
    final cache = MangaReaderPageCache(cacheDirectory: folder);
    addTearDown(() async {
      await cache.waitForMaintenance();
      await folder.delete(recursive: true);
    });
    const chapter = MangaChapter(
      id: 'signed-url-ttl',
      mangaId: 'cache-fixture',
      url: 'fixture:chapter',
      name: 'cache',
    );
    const old = [MangaPage(index: 0, imageUrl: 'fixture:old-signed-page')];
    const fresh = [MangaPage(index: 0, imageUrl: 'fixture:new-signed-page')];
    await cache.put(chapter.mangaId, chapter, old);
    await cache.waitForMaintenance();
    final file = await folder.list().single as File;
    final serialized =
        jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    serialized['timestamp'] = DateTime.now()
        .subtract(const Duration(minutes: 6))
        .millisecondsSinceEpoch;
    await file.writeAsString(jsonEncode(serialized));
    expect(await cache.get(chapter.mangaId, chapter), isNull);
    await cache.put(chapter.mangaId, chapter, fresh);
    expect(
      (await cache.get(chapter.mangaId, chapter))?.single.imageUrl,
      fresh.single.imageUrl,
    );
  });

  test('reader C792: cache maintenance removes old disposable manifests before a recent publication', () async {
    final folder = await Directory.systemTemp.createTemp(
      'reader-evict-oldest-',
    );
    final cache = MangaReaderPageCache(cacheDirectory: folder);
    addTearDown(() async {
      await cache.waitForMaintenance();
      await folder.delete(recursive: true);
    });
    final expired = File('${folder.path}/expired.json');
    // Sparse file: exercise the real 100 MiB cap without allocating buffers.
    final handle = await expired.open(mode: FileMode.write);
    await handle.truncate(MangaReaderPageCache.maxCacheSizeBytes + 1);
    await handle.close();
    await expired.setLastModified(
      DateTime.now().subtract(const Duration(days: 3)),
    );
    const chapter = MangaChapter(
      id: 'current',
      mangaId: 'fixture',
      url: 'fixture:current',
      name: 'current',
    );
    const art = [MangaPage(index: 0, imageUrl: 'fixture:fresh-art')];
    await cache.put(chapter.mangaId, chapter, art);
    await cache.waitForMaintenance();
    expect(await expired.exists(), isFalse);
    expect(
      (await cache.get(chapter.mangaId, chapter))?.single.imageUrl,
      art.single.imageUrl,
    );
  });

  test(
    'cache C764: chapters with the same URL keep separate actual page lists',
    () async {
      final folder = await Directory.systemTemp.createTemp('reader-same-url-');
      final cache = MangaReaderPageCache(cacheDirectory: folder);
      addTearDown(() async {
        await cache.waitForMaintenance();
        await folder.delete(recursive: true);
      });
      const first = MangaChapter(
        id: 'first',
        mangaId: 'title',
        url: 'fixture:shared',
        name: 'A',
      );
      const second = MangaChapter(
        id: 'second',
        mangaId: 'title',
        url: 'fixture:shared',
        name: 'B',
      );
      const artA = [MangaPage(index: 0, imageUrl: 'fixture:art:A')];
      const artB = [MangaPage(index: 0, imageUrl: 'fixture:art:B')];
      await cache.put(first.mangaId, first, artA);
      expect(await cache.get(second.mangaId, second), isNull);
      await cache.put(second.mangaId, second, artB);
      final reopen = MangaReaderPageCache(cacheDirectory: folder);
      expect(
        (await reopen.get(first.mangaId, first))?.single.imageUrl,
        artA.single.imageUrl,
      );
      expect(
        (await reopen.get(second.mangaId, second))?.single.imageUrl,
        artB.single.imageUrl,
      );
      await reopen.remove(second.mangaId, second);
      expect(
        (await reopen.get(first.mangaId, first))?.single.imageUrl,
        artA.single.imageUrl,
      );
    },
  );

  test('a previously read chapter still notices removal and refill', () async {
    const baseline = bool.fromEnvironment('READER_MEASURE_0609_BASELINE');
    final directory = await Directory.systemTemp.createTemp('reader-reread-');
    final cache = MangaReaderPageCache(cacheDirectory: directory);
    final audit = _ReadAudit();
    addTearDown(() async {
      await cache.waitForMaintenance();
      await directory.delete(recursive: true);
    });
    const chapter = MangaChapter(
      id: 'm1-c4',
      mangaId: 'm1',
      url: 'https://reader.test/4',
      name: '٤',
    );
    final pages = [
      MangaPage(index: 0, imageUrl: 'https://reader.test/4/0.png'),
    ];
    await cache.put(chapter.mangaId, chapter, pages);
    await cache.waitForMaintenance();
    final file = await directory.list().single as File;
    final original = await file.readAsBytes();
    await IOOverrides.runWithIOOverrides(() async {
      for (var index = 0; index < 6; index++) {
        final loaded = await cache.get(chapter.mangaId, chapter);
        expect(loaded?.single.imageUrl, pages.single.imageUrl);
      }
      final checks = audit.existsCalls;
      // ignore: avoid_print
      print('READER0609 EXISTS_PROBES $checks');
      expect(checks, baseline ? 6 : 1);
      expect(audit.loaded, 6);
      await file.delete();
      expect(await cache.get(chapter.mangaId, chapter), isNull);
      expect(await cache.get(chapter.mangaId, chapter), isNull);
      await file.writeAsBytes(original);
      expect((await cache.get(chapter.mangaId, chapter))?.single.index, 0);
    }, audit);
  });

  test('large chapter cache hits read the encoded manifest on the worker', () async {
    const stock = bool.fromEnvironment('CYCLE19_READER_CACHE_BASELINE');
    final folder = await Directory.systemTemp.createTemp('reader-worker-io-');
    final writer = MangaReaderPageCache(cacheDirectory: folder);
    final reader = MangaReaderPageCache(cacheDirectory: folder);
    final other = MangaReaderPageCache(cacheDirectory: folder);
    addTearDown(() async {
      await Future.wait([
        writer.waitForMaintenance(),
        reader.waitForMaintenance(),
        other.waitForMaintenance(),
      ]);
      await folder.delete(recursive: true);
    });
    const chapter = MangaChapter(
      id: 'worker-large',
      mangaId: 'fixture',
      url: 'fixture:reader:worker',
      name: 'Reader chapter',
    );
    final pages = [
      for (var index = 0; index < 130; index++)
        MangaPage(
          index: index,
          imageUrl: 'https://reader.test/雪/$index',
          headers: {
            'Referer': chapter.url,
            'x-fixture': '${'雪📚' * 450}-$index',
          },
        ),
    ];
    String digest(List<MangaPage> value) => sha256.convert(utf8.encode(jsonEncode([
      for (final page in value)
        {'index': page.index, 'imageUrl': page.imageUrl, 'headers': page.headers},
    ]))).toString();
    final originalHash = digest(pages);
    Future<void> expectCurrent(MangaReaderPageCache cache, String hash) async {
      final actual = await cache.get(chapter.mangaId, chapter);
      expect(actual, isNotNull);
      final loaded = actual!;
      expect(digest(loaded), hash);
      expect(() => loaded.clear(), throwsUnsupportedError);
    }

    await writer.put(chapter.mangaId, chapter, pages);
    await writer.waitForMaintenance();
    final file = await folder.list().single as File;
    final largeBytes = await file.length();
    expect(largeBytes, greaterThanOrEqualTo(256 * 1024));
    final writerAudit = _ReadAudit();
    await IOOverrides.runWithIOOverrides(() async {
      for (var i = 0; i < 4; i++) {
        await expectCurrent(writer, originalHash);
      }
    }, writerAudit);
    expect(writerAudit.loaded, stock ? 4 : 0);
    expect(writerAudit.loadedBytes, stock ? 4 * largeBytes : 0);

    final readerAudit = _ReadAudit();
    await IOOverrides.runWithIOOverrides(() async {
      for (var i = 0; i < 4; i++) {
        await expectCurrent(reader, originalHash);
      }
    }, readerAudit);
    expect(readerAudit.loaded, stock ? 4 : 1);
    expect(readerAudit.loadedBytes, (stock ? 4 : 1) * largeBytes);
    // ignore: avoid_print
    print('reader_worker_io manifest=$largeBytes '
        'writer_reads=${writerAudit.loaded} writer_bytes=${writerAudit.loadedBytes} '
        'reader_reads=${readerAudit.loaded} reader_bytes=${readerAudit.loadedBytes} '
        'pages_sha256=$originalHash');

    final replacements = [
      for (final page in pages)
        MangaPage(index: page.index, imageUrl: '${page.imageUrl}?rev=2',
            headers: page.headers),
    ];
    final replacementHash = digest(replacements);
    final publishing = other.put(chapter.mangaId, chapter, replacements);
    final overlapping = await Future.wait([
      for (var i = 0; i < 4; i++) reader.get(chapter.mangaId, chapter),
    ]);
    await publishing;
    for (final actual in overlapping) {
      expect(actual, isNotNull);
      expect(digest(actual!), anyOf(originalHash, replacementHash));
    }
    await expectCurrent(reader, replacementHash);

    const small = [MangaPage(index: 7, imageUrl: 'fixture:new-small')];
    final smallHash = digest(small);
    await other.put(chapter.mangaId, chapter, small);
    final smallBytes = await file.length();
    expect(smallBytes, lessThan(256 * 1024));
    final smallAudit = _ReadAudit();
    await IOOverrides.runWithIOOverrides(() async {
      await expectCurrent(reader, smallHash);
      await expectCurrent(reader, smallHash);
    }, smallAudit);
    expect(smallAudit.loaded, stock ? 2 : 1);
    expect(smallAudit.loadedBytes, (stock ? 2 : 1) * smallBytes);

    await other.put(chapter.mangaId, chapter, pages);
    await expectCurrent(reader, originalHash);
    await expectCurrent(reader, originalHash);
    final valid = await file.readAsBytes();
    await file.writeAsBytes([...valid, 0xff]);
    expect(await reader.get(chapter.mangaId, chapter), isNull);
    await file.writeAsBytes(valid);
    await expectCurrent(reader, originalHash);
    final expired = jsonDecode(utf8.decode(valid)) as Map<String, dynamic>;
    expired['timestamp'] = DateTime.now()
        .subtract(const Duration(minutes: 6)).millisecondsSinceEpoch;
    await file.writeAsString(jsonEncode(expired));
    expect(await reader.get(chapter.mangaId, chapter), isNull);
    await file.delete();
    expect(await reader.get(chapter.mangaId, chapter), isNull);
    await other.put(chapter.mangaId, chapter, small);
    await expectCurrent(reader, smallHash);
  });

  test(
    'chapter cache keeps the same UTF-8 bytes and reopens its pages',
    () async {
      final directory = await Directory.systemTemp.createTemp('reader-utf8-');
      final cache = MangaReaderPageCache(cacheDirectory: directory);
      addTearDown(() async {
        await cache.waitForMaintenance();
        await directory.delete(recursive: true);
      });
      const chapter = MangaChapter(
        id: 'رابط',
        mangaId: '雪',
        url: 'https://example.test/رابط/雪"\\123',
        name: 'رسوم 📚',
      );
      final pages = <MangaPage>[
        for (var index = 0; index < 240; index++)
          MangaPage(
            index: index,
            imageUrl: 'https://example.test/صفحة📚/$index.png?tag="\\雪',
            headers: index.isEven
                ? const {}
                : {'Referer': chapter.url, 'Cookie': 'عنوان=$index\n雪'},
          ),
      ];
      await cache.put(chapter.mangaId, chapter, pages);
      final file = await directory.list().single as File;
      final bytes = await file.readAsBytes();
      final data = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
      final stockBytes = utf8.encode(
        jsonEncode(<String, Object?>{
          'timestamp': data['timestamp'],
          'chapterUrl': chapter.url,
          'pages': [
            for (final page in pages)
              <String, Object?>{
                'index': page.index,
                'imageUrl': page.imageUrl,
                if (page.headers.isNotEmpty) 'headers': page.headers,
              },
          ],
        }),
      );
      expect(data['timestamp'], isA<int>());
      expect(bytes, stockBytes);

      final reopened = (await MangaReaderPageCache(cacheDirectory: directory)
          .get(chapter.mangaId, chapter))!;
      expect(
        reopened.map((page) => page.index),
        pages.map((page) => page.index),
      );
      expect(
        reopened.map((page) => page.imageUrl),
        pages.map((page) => page.imageUrl),
      );
      expect(
        reopened.map((page) => page.headers),
        pages.map((page) => page.headers),
      );
    },
  );
}
