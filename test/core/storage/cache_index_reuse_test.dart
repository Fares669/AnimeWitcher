import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const _stock = bool.fromEnvironment('CACHE_INDEX_READY_STOCK');
const _defaultKey = 'libCachedImageData';
const _posterKey = 'animewitcher_posters';

final class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final Directory root;
  Future<String?>? supportHold;
  String get support => '${root.path}/app-support';
  String get temp => '${root.path}/shared-temp';

  @override
  Future<String?> getTemporaryPath() async => temp;

  @override
  Future<String?> getApplicationSupportPath() =>
      supportHold ?? Future<String?>.value(support);
}

Future<_Paths> _fixture() async {
  final root = await Directory.systemTemp.createTemp('aw-cache-index-ready-');
  final paths = _Paths(root);
  final previous = PathProviderPlatform.instance;
  PathProviderPlatform.instance = paths;
  await Directory(paths.support).create();
  await Directory(paths.temp).create();
  addTearDown(() async {
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });
  return paths;
}

CacheObject _row(String key, int index, {String? path}) => CacheObject(
  'https://example.invalid/$key/$index',
  id: index + 1,
  relativePath: path ?? '$index.jpg',
  validTill: DateTime.utc(2030),
  touched: DateTime.utc(2025),
  // Deliberately not the length of any real fixture file: byte accounting
  // must use the disk's current contents, not cached metadata lengths.
  length: index.isEven ? 999 : null,
);

Future<void> _seedIndex(_Paths paths, String key, int rows) async {
  await File('${paths.support}/$key.json').writeAsString(jsonEncode([
    for (var i = 0; i < rows; i++) _row(key, i).toMap(setTouchedToNow: false),
  ]));
}

final class _UnknownRepository extends JsonCacheInfoRepository {
  _UnknownRepository({required super.path});
  int reads = 0;
  bool reject = false;
  @override
  Future<List<CacheObject>> getAllObjects() async {
    reads++;
    if (reject) throw StateError('fixture repository read rejected');
    return super.getAllObjects();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The app uses the actual persistent JSON repository on the Linux CI host.
  // Platform deployments using SQLite exercise the same readiness guard.
  test('warm media size and clear read each real index only once', () async {
    final paths = await _fixture();
    const rows = 300;
    final files = <File>[];
    var bytes = 0;
    for (final key in [_defaultKey, _posterKey]) {
      await _seedIndex(paths, key, rows);
      final directory = await Directory('${paths.temp}/$key').create();
      // The final indexed row is expired/missing on disk.
      for (var i = 0; i < rows - 1; i++) {
        final file = File('${directory.path}/$i.jpg');
        final contents = List<int>.filled(1 + i % 11, 7);
        await file.writeAsBytes(contents);
        files.add(file);
        bytes += contents.length;
      }
    }
    final orphan = await File('${paths.temp}/$_defaultKey/unindexed.jpg').writeAsString('keep');
    final download = await File('${paths.temp}/episode.mp4').writeAsString('download');
    final chapters = await Directory('${paths.temp}/manga_reader_chapter_cache').create();
    final chapter = await File('${chapters.path}/chapter').writeAsString('reader');
    bytes += await chapter.length();
    final storage = StorageService();
    final scans = <(String, bool)>[];
    storage.debugCacheIndexScan = (key, barrier) => scans.add((key, barrier));
    try {
      // Real CacheStore initial open/repository loading. Record a successful
      // barrier before allowing any subsequent warm fast path.
      expect(await storage.computeImageVideoCacheBytes(), bytes);
      expect(scans, [(_defaultKey, true), (_defaultKey, false), (_posterKey, true), (_posterKey, false)]);
      expect(await DefaultCacheManager().config.repo.getAllObjects(), hasLength(rows));
      expect(await posterCacheManager.config.repo.getAllObjects(), hasLength(rows));

      scans.clear();
      for (var run = 0; run < 3; run++) {
        expect(await storage.computeImageVideoCacheBytes(), bytes);
      }
      expect(scans.where((scan) => scan.$2), hasLength(_stock ? 6 : 0));
      expect(scans.where((scan) => !scan.$2), hasLength(6));
      debugPrint('CACHE_INDEX_READY stock=$_stock scans=${scans.length} '
        'barriers=${scans.where((scan) => scan.$2).length} indexedReads=6 '
        'stableIndexRows=$rows bytes=$bytes');
      final defaultRepo = DefaultCacheManager().config.repo;
      final posterRepo = posterCacheManager.config.repo;
      // A newly indexed unsafe name is still validated before any deletion.
      final corrupt = await defaultRepo.insert(CacheObject(
        'https://example.invalid/corrupt', relativePath: '../episode.mp4',
        validTill: DateTime.utc(2030),
      ));
      await expectLater(storage.clearImageVideoCache(), throwsA(isA<FileSystemException>()));
      expect(await files.first.exists(), isTrue);
      expect(await files.last.exists(), isTrue);
      expect(await chapter.exists(), isTrue);
      expect(await download.readAsString(), 'download');
      await defaultRepo.delete(corrupt.id!);

      scans.clear();
      await storage.clearImageVideoCache();
      expect(await storage.computeImageVideoCacheBytes(), 0);
      expect(scans.where((scan) => scan.$2), hasLength(_stock ? 4 : 0));
      expect(scans.where((scan) => !scan.$2), hasLength(4));
      expect(await defaultRepo.getAllObjects(), hasLength(rows));
      expect(await posterRepo.getAllObjects(), hasLength(rows));
      for (final file in files) {
        expect(file.existsSync(), isFalse);
      }
      expect(chapter.existsSync(), isFalse);
      expect(await orphan.readAsString(), 'keep');
      expect(await download.readAsString(), 'download');
      debugPrint('CACHE_INDEX_CLEAR stock=$_stock scans=${scans.length} '
        'barriers=${scans.where((scan) => scan.$2).length} indexedReads=4 remainingBytes=0');
    } finally {
      await DefaultCacheManager().dispose();
      await posterCacheManager.dispose();
    }
  });

  test('unfinished open waits on the store; closing and reopening retire proof', () async {
    final paths = await _fixture();
    const key = 'cache-cold';
    await _seedIndex(paths, key, 3);
    final gate = Completer<String?>();
    paths.supportHold = gate.future;
    final repo = JsonCacheInfoRepository(databaseName: key);
    final manager = CacheManager(Config(key, repo: repo));
    final storage = StorageService();
    final calls = <bool>[];
    storage.debugCacheIndexScan = (_, barrier) => calls.add(barrier);
    try {
      var done = false;
      final pending = storage.debugReadIndexedCacheObjects(manager).then((rows) {
        done = true;
        return rows;
      });
      await Future<void>.delayed(Duration.zero);
      expect(done, isFalse);
      expect(repo.openCompleter?.isCompleted, isFalse);
      expect(calls, [true]);
      gate.complete(paths.support);
      final first = await pending;
      expect(first.map((row) => row.relativePath), ['0.jpg', '1.jpg', '2.jpg']);
      expect(calls, [true, false]);
      calls.clear();
      expect(await storage.debugReadIndexedCacheObjects(manager), hasLength(3));
      expect(calls, _stock ? [true, false] : [false]);

      // Close synchronously retires the readiness while the confirmed-future
      // continuation is queued. JSON lists remain accessible after close;
      // retain the old store path instead of trusting the retired token.
      calls.clear();
      final duringClose = storage.debugReadIndexedCacheObjects(manager);
      await repo.close();
      expect(repo.openCompleter, isNull);
      expect(await duringClose, hasLength(3));
      expect(calls, [true, false]);
      final prior = repo.openCompleter;
      paths.supportHold = null;
      await repo.open();
      expect(identical(repo.openCompleter, prior), isFalse);
      calls.clear();
      expect(await storage.debugReadIndexedCacheObjects(manager), hasLength(3));
      expect(calls, [true, false]);
      calls.clear();
      expect(await storage.debugReadIndexedCacheObjects(manager), hasLength(3));
      expect(calls, _stock ? [true, false] : [false]);
    } finally {
      if (!gate.isCompleted) gate.complete(paths.support);
      await manager.dispose();
    }
  });

  test('a separately recovered repository cannot bypass a failed store open', () async {
    final paths = await _fixture();
    const key = 'cache-failed-open';
    await _seedIndex(paths, key, 2);
    final gate = Completer<String?>();
    paths.supportHold = gate.future;
    final repo = JsonCacheInfoRepository(databaseName: key);
    final manager = CacheManager(Config(key, repo: repo));
    final storage = StorageService();
    final calls = <bool>[];
    storage.debugCacheIndexScan = (_, barrier) => calls.add(barrier);
    final failure = StateError('fixture open failed');
    final first = expectLater(storage.debugReadIndexedCacheObjects(manager), throwsA(same(failure)));
    gate.completeError(failure);
    await first;
    expect(calls, [true]);
    expect(repo.openCompleter?.isCompleted, isFalse);
    await repo.close();
    paths.supportHold = null;
    await repo.open();
    expect(repo.openCompleter?.isCompleted, isTrue);
    expect(await repo.getAllObjects(), hasLength(2));
    calls.clear();
    await expectLater(storage.debugReadIndexedCacheObjects(manager), throwsA(same(failure)));
    expect(calls, [true]);
    await expectLater(manager.store.dispose(), throwsA(same(failure)));
    await manager.dispose();
    expect(repo.openCompleter, isNull);
  });

  test('unknown repositories keep both actual reads and original failure', () async {
    final paths = await _fixture();
    const key = 'cache-custom';
    await _seedIndex(paths, key, 2);
    final repo = _UnknownRepository(path: '${paths.support}/$key.json');
    final manager = CacheManager(Config(key, repo: repo));
    final storage = StorageService();
    try {
      expect(await storage.debugReadIndexedCacheObjects(manager), hasLength(2));
      expect(await storage.debugReadIndexedCacheObjects(manager), hasLength(2));
      expect(repo.reads, 4);
      repo.reject = true;
      await expectLater(storage.debugReadIndexedCacheObjects(manager), throwsStateError);
      expect(repo.reads, 5);
    } finally {
      await manager.dispose();
    }
  });
}
