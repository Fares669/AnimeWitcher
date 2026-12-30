import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/services/download_v2/manga_chapter_manifest_v2.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_controller.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_page_cache.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../../support/manga_image_fixtures.dart';

const _stock = bool.fromEnvironment('AW_OFFLINE_ABORT_STOCK');
const _mangaId = 'offline-abort-fixture';
const _pageBody = 96 * 1024;
final _bytes = Uint8List(_pageBody)..setAll(0, tinyMangaJpeg);
final _digest = sha256.convert(_bytes).toString();

class _Trace {
  final starts = <String>[];
  int open = 0;
  int peak = 0;

  void opened() {
    open++;
    if (open > peak) peak = open;
  }
}

class _ChapterTrace {
  _ChapterTrace(this.id, {bool holdList = false, bool holdReads = false})
    : releaseListing = holdList ? Completer<void>() : null,
      releaseReads = holdReads ? Completer<void>() : null;

  final String id;
  final listedFiles = <String>[];
  final firstEntry = Completer<void>();
  final firstRead = Completer<void>();
  final listingFinished = Completer<void>();
  final readCohortReady = Completer<void>();
  final Completer<void>? releaseListing;
  final Completer<void>? releaseReads;
  int entries = 0;
  int stats = 0;
  int statCompletions = 0;
  int uriReads = 0;
  int opens = 0;
  int reads = 0;
  int bytes = 0;
  int closes = 0;

  String get counts =>
      'entries=$entries stats=$stats opens=$opens reads=$reads bytes=$bytes closes=$closes';

  void release() {
    final listing = releaseListing;
    if (listing != null && !listing.isCompleted) listing.complete();
    final reads = releaseReads;
    if (reads != null && !reads.isCompleted) reads.complete();
  }
}

final class _TraceIO extends IOOverrides {
  _TraceIO(this.trace, this.byPath);
  final _Trace trace;
  final Map<String, _ChapterTrace> byPath;

  @override
  Directory createDirectory(String path) {
    final real = super.createDirectory(path);
    final tracker = byPath[path];
    return tracker == null ? real : _TraceDirectory(real, tracker, trace);
  }
}

class _TraceDirectory implements Directory {
  _TraceDirectory(this.real, this.chapter, this.trace);
  final Directory real;
  final _ChapterTrace chapter;
  final _Trace trace;

  @override
  String get path => real.path;

  @override
  Future<bool> exists() => real.exists();

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) async* {
    try {
      await for (final entity in real.list(
        recursive: recursive,
        followLinks: followLinks,
      )) {
        if (++chapter.entries == 1) {
          chapter.firstEntry.complete();
          await chapter.releaseListing?.future;
        }
        if (entity is File) chapter.listedFiles.add(entity.path);
        yield entity is File ? _TraceFile(entity, chapter, trace) : entity;
      }
    } finally {
      chapter.listingFinished.complete();
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TraceFile implements File {
  _TraceFile(this.real, this.chapter, this.trace);
  final File real;
  final _ChapterTrace chapter;
  final _Trace trace;
  bool _began = false;

  @override
  String get path => real.path;
  @override
  Uri get uri {
    chapter.uriReads++;
    return real.uri;
  }

  @override
  Future<FileStat> stat() async {
    chapter.stats++;
    if (!_began) {
      _began = true;
      trace.starts.add(chapter.id);
    }
    final stat = await real.stat();
    chapter.statCompletions++;
    return stat;
  }

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async {
    final actual = await real.open(mode: mode);
    chapter.opens++;
    trace.opened();
    return _TraceHandle(actual, chapter, trace);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TraceHandle implements RandomAccessFile {
  _TraceHandle(this.real, this.chapter, this.trace);
  final RandomAccessFile real;
  final _ChapterTrace chapter;
  final _Trace trace;

  @override
  Future<Uint8List> read(int count) async {
    if (++chapter.reads == 1) chapter.firstRead.complete();
    if (chapter.reads == 4) chapter.readCohortReady.complete();
    await chapter.releaseReads?.future;
    final value = await real.read(count);
    chapter.bytes += value.length;
    return value;
  }

  @override
  Future<void> close() async {
    try {
      await real.close();
    } finally {
      chapter.closes++;
      trace.open--;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _OfflineOnly extends AnimeWitcherProvider {
  int calls = 0;
  @override
  String get packageName => 'fixture';
  @override
  String get name => 'fixture';
  @override
  String get mainUrl => 'https://offline-fixture.invalid';
  @override
  String get version => '1';
  @override
  List<String> get languages => const ['ar'];
  @override
  Set<ProviderType> get supportedTypes => const {ProviderType.manga};
  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async => const [];
  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => const {};
  @override
  Future<MultimediaItem> getDetails(String url) async =>
      throw StateError('unexpected details');
  @override
  Future<List<StreamResult>> loadStreams(String url) async => const [];

  @override
  Future<List<MangaPage>> getMangaChapterPages(
    String mangaUrl,
    MangaChapter chapter,
  ) async {
    calls++;
    throw StateError('unexpected network fetch');
  }
}

class _Progress extends StorageService {
  final _values = <String, String>{};
  @override
  String? getString(String key) => _values[key];
  @override
  Future<void> setString(String key, String? value) async {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }
}

MangaReaderController _reader(
  Directory chapter,
  String id,
  _OfflineOnly source,
) => MangaReaderController(
  provider: source,
  progressRepository: MangaReadingRepository(_Progress()),
  manga: MultimediaItem(
    title: 'مانجا',
    url: 'manga://$_mangaId',
    posterUrl: '',
    contentType: MultimediaContentType.manga,
  ),
  chapter: MangaChapter(
    id: id,
    mangaId: _mangaId,
    name: 'الفصل $id',
    url: 'chapter://$id',
  ),
  chapters: const [],
  localChapterDirectory: chapter.path,
);

MangaChapterManifestV2 _manifest(String id, {int count = 4}) =>
    MangaChapterManifestV2(
      version: MangaChapterManifestV2.currentVersion,
      mangaId: _mangaId,
      chapterId: id,
      pageCount: count,
      completedIndexes: {for (var index = 0; index < count; index++) index},
      isComplete: true,
      pageDigests: {for (var index = 0; index < count; index++) index: _digest},
    );

String _pageName(int index) => '${(index + 1).toString().padLeft(4, '0')}.jpg';

Future<Directory> _folder(Directory root, String id, {int count = 4}) async {
  final folder = await Directory(p.join(root.path, id)).create();
  await _manifest(id, count: count).writeTo(folder);
  for (var index = 0; index < count; index++) {
    await File(p.join(folder.path, _pageName(index))).writeAsBytes(_bytes);
  }
  return folder;
}

Future<Directory> _temp() async {
  final root = await Directory.systemTemp.createTemp('aw-reader-abort-');
  addTearDown(() => root.delete(recursive: true));
  return root;
}

void _hasExactPages(MangaReaderController controller, Directory folder) {
  expect(controller.error, isNull);
  expect(controller.isLoading, isFalse);
  expect(controller.pages.map((page) => page.index), [0, 1, 2, 3]);
  expect(controller.pages.map((page) => page.imageUrl), [
    for (var index = 0; index < 4; index++)
      File(p.join(folder.path, _pageName(index))).uri.toString(),
  ]);
}

String get _complete =>
    'entries=5 stats=8 opens=4 reads=16 bytes=${4 * _pageBody} closes=4';

class _FallbackSource extends Fake implements AnimeWitcherProvider {
  int calls = 0;
  @override
  Future<List<MangaPage>> getMangaChapterPages(
    String url,
    MangaChapter chapter,
  ) async {
    calls++;
    return const [
      MangaPage(index: 0, imageUrl: 'fixture:remote-explicit-retry'),
    ];
  }
}

Future<void> _awaitCompleteLocalCheck(_ChapterTrace trace, int count) async {
  final deadline = Stopwatch()..start();
  while (trace.statCompletions < count * 2 &&
      deadline.elapsed < const Duration(seconds: 10)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(trace.statCompletions, count * 2);
  expect(trace.closes, count);
  await Future<void>.delayed(Duration.zero);
}

void main() {
  for (final corruptAfterPreload in [false, true]) {
    test('offline adjacent preload does not materialize page URLs '
        'corrupt=$corruptAfterPreload', () async {
      const stock = bool.fromEnvironment('CYCLE20_OFFLINE_PRELOAD_BASELINE');
      final count = corruptAfterPreload ? 8 : 128;
      final root = await _temp();
      final first = await _folder(root, 'preload-a');
      final next = await _folder(root, 'preload-b', count: count);
      const a = MangaChapter(id: 'preload-a', mangaId: _mangaId,
          url: 'fixture:preload-a', name: 'A', number: 1);
      const b = MangaChapter(id: 'preload-b', mangaId: _mangaId,
          url: 'fixture:preload-b', name: 'B', number: 2);
      final source = _FallbackSource();
      final controller = MangaReaderController(
        provider: source,
        progressRepository: MangaReadingRepository(_Progress()),
        manga: MultimediaItem(title: 'Offline', url: 'fixture:preload-book',
            posterUrl: ''),
        chapter: a,
        chapters: const [a, b],
        localChapterDirectory: first.path,
        localChapterDirectoryFor: (chapter) async =>
            chapter.id == a.id ? first.path : next.path,
        pageCache: MangaReaderPageCache(cacheDirectory: Directory(p.join(root.path, 'cache'))),
      );
      addTearDown(controller.close);
      final trace = _Trace();
      final initial = _ChapterTrace('initial');
      final speculative = _ChapterTrace('adjacent');
      final visible = _ChapterTrace('visible');
      final returnPreload = _ChapterTrace('return-preload');
      final byPath = {first.path: initial, next.path: speculative};
      await IOOverrides.runWithIOOverrides(() async {
        await controller.load();
        _hasExactPages(controller, first);
        await _awaitCompleteLocalCheck(speculative, count);
        expect(controller.currentChapter, a);
        expect(source.calls, 0);
        expect(speculative.opens, count);
        expect(speculative.bytes, count * _pageBody);
        expect(speculative.reads, count * 4);
        expect(speculative.uriReads, stock ? count : 0);
        // ignore: avoid_print
        print('offline_preload pages=$count uri_reads=${speculative.uriReads} '
            'integrity_bytes=${speculative.bytes} opens=${speculative.opens}');
        if (corruptAfterPreload) {
          final changed = Uint8List.fromList(_bytes)..[_bytes.length - 1] = 1;
          await File(p.join(next.path, _pageName(0))).writeAsBytes(changed);
        }
        // A visible open independently repeats validation.
        byPath[next.path] = visible;
        byPath[first.path] = returnPreload;
        await controller.openChapter(b);
        expect(controller.currentChapter, b);
        expect(controller.error, isNull);
        if (corruptAfterPreload) {
          expect(source.calls, 1);
          expect(controller.pages.single.imageUrl, 'fixture:remote-explicit-retry');
          expect(visible.opens, greaterThan(0));
          expect(visible.uriReads, 0);
        } else {
          expect(source.calls, 0);
          expect(visible.uriReads, count);
          expect(visible.bytes, count * _pageBody);
          expect(controller.pages.map((page) => page.index),
              List<int>.generate(count, (index) => index));
          expect(controller.pages.map((page) => page.imageUrl), [
            for (var index = 0; index < count; index++)
              File(p.join(next.path, _pageName(index))).uri.toString(),
          ]);
        }
        await _awaitCompleteLocalCheck(returnPreload, 4);
        expect(trace.open, 0);
        await controller.close();
      }, _TraceIO(trace, byPath));
    });
  }
  test('reader C779: stale registry on refresh cannot mask the exact valid explicit download', () async {
    final root = await _temp();
    final explicit = await _folder(root, 'actual');
    final stale = await _folder(root, 'unrelated');
    const chapter = MangaChapter(
      id: 'actual',
      mangaId: _mangaId,
      url: 'fixture:actual',
      name: 'actual',
    );
    final source = _FallbackSource();
    final controller = MangaReaderController(
      provider: source,
      progressRepository: MangaReadingRepository(_Progress()),
      manga: MultimediaItem(
        title: 'Offline',
        url: 'fixture:book',
        posterUrl: '',
      ),
      chapter: chapter,
      chapters: const [],
      localChapterDirectory: explicit.path,
      localChapterDirectoryFor: (_) async => stale.path,
    );
    addTearDown(controller.close);
    await controller.load();
    _hasExactPages(controller, explicit);
    await controller.reload();
    expect(
      source.calls,
      0,
      reason: 'wrong registry identity cannot displace valid local art',
    );
    _hasExactPages(controller, explicit);
  });

  test('reader C780: registry read failure cannot conceal an exact route download on refresh', () async {
    final root = await _temp();
    final folder = await _folder(root, 'registry-error');
    const chapter = MangaChapter(
      id: 'registry-error',
      mangaId: _mangaId,
      url: 'fixture:registry-error',
      name: 'actual',
    );
    final source = _OfflineOnly();
    var reads = 0;
    final controller = MangaReaderController(
      provider: source,
      progressRepository: MangaReadingRepository(_Progress()),
      manga: MultimediaItem(
        title: 'Offline',
        url: 'fixture:book',
        posterUrl: '',
      ),
      chapter: chapter,
      chapters: const [],
      localChapterDirectory: folder.path,
      localChapterDirectoryFor: (_) async {
        reads++;
        throw StateError('fixture catalogue hydration failure');
      },
    );
    addTearDown(controller.close);
    await controller.load();
    await controller.reload();
    _hasExactPages(controller, folder);
    expect(reads, 1);
    expect(source.calls, 0);
  });

  test('reader C781: the explicit folder from one chapter must not be used by a nearby chapter', () async {
    final root = await _temp();
    final folder = await _folder(root, 'direct-only');
    const current = MangaChapter(
      id: 'direct-only',
      mangaId: _mangaId,
      url: 'fixture:direct',
      name: 'first',
    );
    const next = MangaChapter(
      id: 'next',
      mangaId: _mangaId,
      url: 'fixture:next',
      name: 'second',
    );
    final source = _FallbackSource();
    final controller = MangaReaderController(
      provider: source,
      progressRepository: MangaReadingRepository(_Progress()),
      manga: MultimediaItem(
        title: 'Offline',
        url: 'fixture:book',
        posterUrl: '',
      ),
      chapter: current,
      chapters: const [],
      localChapterDirectory: folder.path,
      localChapterDirectoryFor: (_) async => folder.path,
    );
    addTearDown(controller.close);
    await controller.load();
    _hasExactPages(controller, folder);
    await controller.openChapter(next);
    expect(controller.currentChapter, next);
    expect(controller.pages.single.imageUrl, 'fixture:remote-explicit-retry');
    expect(source.calls, 1);
  });

  test('reader C782: a missing explicit path does not prevent matching local registry recovery on first open', () async {
    final root = await _temp();
    final folder = await _folder(root, 'recover');
    const chapter = MangaChapter(
      id: 'recover',
      mangaId: _mangaId,
      url: 'fixture:recover',
      name: 'verified',
    );
    final source = _OfflineOnly();
    final controller = MangaReaderController(
      provider: source,
      progressRepository: MangaReadingRepository(_Progress()),
      manga: MultimediaItem(
        title: 'Offline',
        url: 'fixture:book',
        posterUrl: '',
      ),
      chapter: chapter,
      chapters: const [],
      localChapterDirectory: p.join(root.path, 'no-such-folder'),
      localChapterDirectoryFor: (_) async => folder.path,
    );
    addTearDown(controller.close);
    await controller.load();
    _hasExactPages(controller, folder);
    expect(source.calls, 0);
  });

  test(
    'offline C767: refresh follows a newly relocated verified download',
    () async {
      final root = await _temp();
      final oldRoot = await Directory(p.join(root.path, 'original')).create();
      final newRoot = await Directory(p.join(root.path, 'relocated')).create();
      final oldFolder = await _folder(oldRoot, 'move');
      final newFolder = await _folder(newRoot, 'move');
      const chapter = MangaChapter(
        id: 'move',
        mangaId: _mangaId,
        url: 'chapter://move',
        name: 'محمّل',
      );
      String? authoritative;
      final source = _OfflineOnly();
      final reader = MangaReaderController(
        provider: source,
        progressRepository: MangaReadingRepository(_Progress()),
        manga: MultimediaItem(
          title: 'مانجا',
          url: 'manga://$_mangaId',
          posterUrl: '',
        ),
        chapter: chapter,
        chapters: const [],
        localChapterDirectory: oldFolder.path,
        localChapterDirectoryFor: (_) async => authoritative,
      );
      addTearDown(reader.close);
      await reader.load();
      _hasExactPages(reader, oldFolder);
      authoritative = newFolder.path;
      await reader.reload();
      _hasExactPages(reader, newFolder);
      expect(source.calls, 0);
    },
  );

  test(
    'a newer archive supersedes a retained directory during validation',
    () async {
      final root = await _temp();
      final oldRoot = await Directory(p.join(root.path, 'original')).create();
      final newRoot = await Directory(p.join(root.path, 'relocated')).create();
      final oldFolder = await _folder(oldRoot, 'move');
      final newFolder = await _folder(newRoot, 'move');
      const chapter = MangaChapter(
        id: 'move',
        mangaId: _mangaId,
        url: 'chapter://move',
        name: 'محمّل',
      );
      final source = _OfflineOnly();
      final trace = _Trace();
      final oldTrace = _ChapterTrace('pending', holdList: true);
      addTearDown(oldTrace.release);
      var snapshotStillOwned = true;
      final reader = MangaReaderController(
        provider: source,
        progressRepository: MangaReadingRepository(_Progress()),
        manga: MultimediaItem(
          title: 'مانجا',
          url: 'manga://$_mangaId',
          posterUrl: '',
        ),
        chapter: chapter,
        chapters: const [],
        localChapterDirectory: oldFolder.path,
        localChapterDirectoryStillOwned: () => snapshotStillOwned,
        localChapterDirectoryFor: (_) async => newFolder.path,
      );
      addTearDown(reader.close);
      final published = <List<MangaPage>>[];
      reader.addListener(() {
        if (reader.pages.isNotEmpty) published.add(reader.pages);
      });
      try {
        await IOOverrides.runWithIOOverrides(() async {
          final load = reader.load();
          await oldTrace.firstEntry.future.timeout(const Duration(seconds: 5));
          expect(reader.pages, isEmpty);
          expect(source.calls, 0);
          snapshotStillOwned = false;
          oldTrace.release();
          await load.timeout(const Duration(seconds: 5));
        }, _TraceIO(trace, {oldFolder.path: oldTrace}));
      } finally {
        oldTrace.release();
      }
      _hasExactPages(reader, newFolder);
      expect(published, [reader.pages]);
      expect(oldTrace.opens, 0);
      expect(await oldFolder.exists(), isTrue);
      expect(source.calls, 0);
    },
  );

  test('offline C768: damaged download can fall back to source and re-enter offline once repaired', () async {
    final root = await _temp();
    final folder = await _folder(root, 'repair');
    const chapter = MangaChapter(
      id: 'repair',
      mangaId: _mangaId,
      url: 'chapter://repair',
      name: 'محمّل',
    );
    final source = _FallbackSource();
    final reader = MangaReaderController(
      provider: source,
      progressRepository: MangaReadingRepository(_Progress()),
      manga: MultimediaItem(
        title: 'مانجا',
        url: 'manga://$_mangaId',
        posterUrl: '',
      ),
      chapter: chapter,
      chapters: const [],
      localChapterDirectory: folder.path,
    );
    addTearDown(reader.close);
    await reader.load();
    _hasExactPages(reader, folder);
    final missing = File(p.join(folder.path, _pageName(2)));
    await missing.delete();
    await reader.reload();
    expect(reader.pages.map((page) => page.imageUrl), [
      'fixture:remote-explicit-retry',
    ]);
    expect(source.calls, 1);
    await missing.writeAsBytes(_bytes);
    await reader.reload();
    _hasExactPages(reader, folder);
    expect(source.calls, 1);
  });

  test('offline C765: selecting B retires A’s in-flight local validation without disposing the reader', () async {
    final root = await _temp();
    final a = await _folder(root, 'superseded');
    final b = await _folder(root, 'active');
    for (var i = 0; i < 75; i++) {
      await File(p.join(a.path, 'ignored$i.tmp')).create();
    }
    const older = MangaChapter(
      id: 'superseded',
      mangaId: _mangaId,
      url: 'chapter://old',
      name: 'قديم',
    );
    const newer = MangaChapter(
      id: 'active',
      mangaId: _mangaId,
      url: 'chapter://new',
      name: 'الحالي',
    );
    final oldTrace = _ChapterTrace('superseded', holdList: true);
    final newTrace = _ChapterTrace('active');
    final trace = _Trace();
    final source = _OfflineOnly();
    addTearDown(oldTrace.release);
    final reader = MangaReaderController(
      provider: source,
      progressRepository: MangaReadingRepository(_Progress()),
      manga: MultimediaItem(
        title: 'مانجا',
        url: 'manga://$_mangaId',
        posterUrl: '',
      ),
      chapter: older,
      chapters: const [],
      localChapterDirectoryFor: (chapter) async =>
          chapter.id == older.id ? a.path : b.path,
    );
    addTearDown(reader.close);
    await IOOverrides.runWithIOOverrides(() async {
      final original = reader.load();
      await oldTrace.firstEntry.future.timeout(const Duration(seconds: 5));
      await reader.openChapter(newer).timeout(const Duration(seconds: 5));
      expect(reader.currentChapter, newer);
      _hasExactPages(reader, b);
      oldTrace.release();
      await original;
    }, _TraceIO(trace, {a.path: oldTrace, b.path: newTrace}));

    print('OFFLINE_SWITCH_RETIRED ${oldTrace.counts}');
    expect(oldTrace.entries, 1);
    expect(oldTrace.opens, 0);
    expect(oldTrace.bytes, 0);
    expect(source.calls, 0);
    _hasExactPages(reader, b);
  });

  test('offline C766: a valid explicit download opens before the library projection is ready', () async {
    final root = await _temp();
    final downloaded = await _folder(root, 'direct');
    const chapter = MangaChapter(
      id: 'direct',
      mangaId: _mangaId,
      url: 'chapter://direct',
      name: 'محمّل',
    );
    final registry = Completer<String?>();
    var registryRequests = 0;
    final source = _OfflineOnly();
    final reader = MangaReaderController(
      provider: source,
      progressRepository: MangaReadingRepository(_Progress()),
      manga: MultimediaItem(
        title: 'مانجا',
        url: 'manga://$_mangaId',
        posterUrl: '',
      ),
      chapter: chapter,
      chapters: const [],
      localChapterDirectory: downloaded.path,
      localChapterDirectoryFor: (_) {
        registryRequests++;
        return registry.future;
      },
    );
    addTearDown(reader.close);
    try {
      await reader.load().timeout(const Duration(seconds: 2));
      _hasExactPages(reader, downloaded);
      expect(registryRequests, 0);
      expect(source.calls, 0);
    } finally {
      registry.complete(null);
    }
  });

  test(
    'disposing the real reader stops consuming a retired local listing',
    () async {
      final root = await _temp();
      final folder = await _folder(root, 'list');
      for (var index = 0; index < 315; index++) {
        await File(p.join(folder.path, 'ignored$index.tmp')).create();
      }
      final trace = _Trace();
      final listing = _ChapterTrace('list', holdList: true);
      addTearDown(listing.release);
      final provider = _OfflineOnly();
      final reader = _reader(folder, 'list', provider);
      addTearDown(reader.close);

      await IOOverrides.runWithIOOverrides(() async {
        final loading = reader.load();
        await listing.firstEntry.future.timeout(const Duration(seconds: 5));
        expect(reader.pages, isEmpty);
        reader.dispose();
        listing.release();
        await loading;
      }, _TraceIO(trace, {folder.path: listing}));

      expect(reader.pages, isEmpty);
      expect(reader.error, isNull);
      expect(provider.calls, 0);
      expect(trace.starts, isEmpty);
      expect(trace.open, 0);
      expect(
        listing.counts,
        'entries=${_stock ? 320 : 1} stats=0 opens=0 reads=0 bytes=0 closes=0',
      );
      print('OFFLINE_LIST_ABORT ${listing.counts}');
    },
  );

  test('disposed queued reader never steals integrity work from live FIFO waiters', () async {
    final root = await _temp();
    final a = await _folder(root, 'a');
    final b = await _folder(root, 'b');
    final c = await _folder(root, 'c');
    final d = await _folder(root, 'd');
    final trace = _Trace();
    final hold = _ChapterTrace('a', holdReads: true);
    final retired = _ChapterTrace('b');
    final olderLive = _ChapterTrace('c');
    final newerLive = _ChapterTrace('d');
    addTearDown(hold.release);
    final provider = _OfflineOnly();
    final aReader = _reader(a, 'a', provider);
    final bReader = _reader(b, 'b', provider);
    final cReader = _reader(c, 'c', provider);
    final dReader = _reader(d, 'd', provider);
    for (final reader in [aReader, bReader, cReader, dReader]) {
      addTearDown(reader.close);
    }

    await IOOverrides.runWithIOOverrides(
      () async {
        final aLoad = aReader.load();
        await hold.readCohortReady.future.timeout(const Duration(seconds: 5));
        expect(trace.open, 4);
        final bLoad = bReader.load();
        await retired.listingFinished.future.timeout(
          const Duration(seconds: 5),
        );
        await Future<void>.delayed(Duration.zero);
        final cLoad = cReader.load();
        await olderLive.listingFinished.future.timeout(
          const Duration(seconds: 5),
        );
        await Future<void>.delayed(Duration.zero);
        final dLoad = dReader.load();
        await newerLive.listingFinished.future.timeout(
          const Duration(seconds: 5),
        );
        await Future<void>.delayed(Duration.zero);
        expect(trace.starts, List.filled(4, 'a'));
        expect(retired.stats, 0);
        for (final reader in [aReader, bReader, cReader, dReader]) {
          expect(reader.pages, isEmpty);
        }
        bReader.dispose();
        hold.release();
        await Future.wait([aLoad, bLoad, cLoad, dLoad]);
      },
      _TraceIO(trace, {
        a.path: hold,
        b.path: retired,
        c.path: olderLive,
        d.path: newerLive,
      }),
    );

    expect(trace.starts, [
      ...List.filled(4, 'a'),
      if (_stock) ...List.filled(4, 'b'),
      ...List.filled(4, 'c'),
      ...List.filled(4, 'd'),
    ]);
    expect(trace.open, 0);
    expect(trace.peak, 4);
    expect(provider.calls, 0);
    expect(bReader.pages, isEmpty);
    expect(bReader.error, isNull);
    _hasExactPages(aReader, a);
    _hasExactPages(cReader, c);
    _hasExactPages(dReader, d);
    expect(hold.counts, _complete);
    expect(olderLive.counts, _complete);
    expect(newerLive.counts, _complete);
    expect(
      retired.counts,
      _stock ? _complete : 'entries=5 stats=0 opens=0 reads=0 bytes=0 closes=0',
    );
    print('OFFLINE_QUEUE_ABORT ${retired.counts}');
    print(
      'OFFLINE_QUEUE_ACTIVE peak=${trace.peak} holders=4 siblings=8 per_chapter=${hold.counts}',
    );
  });

  test('already admitted hash completes and retires without publishing a partial chapter', () async {
    final root = await _temp();
    final folder = await _folder(root, 'accepted');
    final trace = _Trace();
    final started = _ChapterTrace('accepted', holdReads: true);
    addTearDown(started.release);
    final provider = _OfflineOnly();
    final reader = _reader(folder, 'accepted', provider);
    addTearDown(reader.close);

    await IOOverrides.runWithIOOverrides(() async {
      final loading = reader.load();
      await started.readCohortReady.future.timeout(const Duration(seconds: 5));
      expect(trace.open, 4);
      expect(reader.pages, isEmpty);
      reader.dispose();
      started.release();
      await loading;
    }, _TraceIO(trace, {folder.path: started}));

    expect(reader.pages, isEmpty);
    expect(reader.error, isNull);
    expect(provider.calls, 0);
    expect(started.counts, _complete);
    expect(trace.open, 0);
    expect(trace.peak, 4);
    print('OFFLINE_ACCEPTED_CONTROL ${started.counts}');
  });

  test('an admitted bad digest may finish but retirement skips its alternate extension', () async {
    final root = await _temp();
    final folder = await Directory(p.join(root.path, 'duplicates')).create();
    await _manifest('duplicates', count: 1).writeTo(folder);
    final choices = [
      File(p.join(folder.path, '0001.jpg')),
      File(p.join(folder.path, '0001.jpeg')),
    ];
    for (final choice in choices) {
      await choice.writeAsBytes(_bytes);
    }
    final order = await folder
        .list(followLinks: false)
        .where((entity) => choices.any((choice) => choice.path == entity.path))
        .toList();
    final firstPath = order.first.path;
    final altered = Uint8List.fromList(_bytes);
    altered[altered.length - 1] = 1;
    await File(firstPath).writeAsBytes(altered);

    final trace = _Trace();
    final chapter = _ChapterTrace('duplicates', holdReads: true);
    addTearDown(chapter.release);
    final provider = _OfflineOnly();
    final reader = _reader(folder, 'duplicates', provider);
    addTearDown(reader.close);

    await IOOverrides.runWithIOOverrides(() async {
      final loading = reader.load();
      await chapter.firstRead.future.timeout(const Duration(seconds: 5));
      expect(
        chapter.listedFiles.firstWhere(
          (path) => choices.any((choice) => choice.path == path),
        ),
        firstPath,
      );
      expect(trace.open, 1);
      expect(reader.pages, isEmpty);
      reader.dispose();
      chapter.release();
      await loading;
    }, _TraceIO(trace, {folder.path: chapter}));

    expect(reader.pages, isEmpty);
    expect(reader.error, isNull);
    expect(provider.calls, 0);
    expect(trace.peak, 1);
    expect(trace.open, 0);
    expect(
      chapter.counts,
      _stock
          ? 'entries=3 stats=3 opens=2 reads=8 bytes=${2 * _pageBody} closes=2'
          : 'entries=3 stats=1 opens=1 reads=4 bytes=$_pageBody closes=1',
    );
    print('OFFLINE_DUPLICATE_ABORT ${chapter.counts}');
  });
}
