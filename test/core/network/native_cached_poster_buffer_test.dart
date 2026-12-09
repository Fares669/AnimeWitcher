import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:file/file.dart' as package_file;
import 'package:file/local.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

class _PosterCacheFixture extends BaseCacheManager {
  final responses = StreamController<FileResponse>();
  bool? progress;

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) {
    progress = withProgress;
    return responses.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MeasuredFile implements package_file.File {
  _MeasuredFile(this.file);
  final package_file.File file;
  int dartReads = 0;
  int dartBytes = 0;

  @override
  String get path => file.path;

  @override
  package_file.FileSystem get fileSystem => file.fileSystem;

  @override
  Future<Uint8List> readAsBytes() async {
    dartReads++;
    final bytes = await file.readAsBytes();
    dartBytes += bytes.length;
    return bytes;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Uint8List _encoded(int w, int h, int seed) {
  final source = Uint8List(w * h * 4);
  var state = seed;
  for (var i = 0; i < source.length; i += 4) {
    state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
    source[i] = state >> 24;
    source[i + 1] = state >> 16;
    source[i + 2] = state >> 8;
    source[i + 3] = 255;
  }
  return image.encodeJpg(
    image.Image.fromBytes(
      width: w,
      height: h,
      bytes: source.buffer,
      order: image.ChannelOrder.rgba,
    ),
    quality: 93,
  );
}

Future<Uint8List> _rgba(ui.Image image) async =>
    Uint8List.sublistView((await image.toByteData())!);

Future<Uint8List> _expected(Uint8List encoded) async {
  final codec = await ui.instantiateImageCodec(encoded);
  final image = (await codec.getNextFrame()).image;
  try {
    return await _rgba(image);
  } finally {
    image.dispose();
    codec.dispose();
  }
}

Future<void> _waitFor(bool Function() ready) async {
  final stopwatch = Stopwatch()..start();
  while (!ready() && stopwatch.elapsed < const Duration(seconds: 9)) {
    await Future<void>.delayed(const Duration(milliseconds: 8));
  }
  expect(ready(), isTrue);
}

Future<void> _expectNoSourceHandle(String path) async {
  if (!Platform.isLinux) return;
  await for (final entity in Directory(
    '/proc/self/fd',
  ).list(followLinks: false)) {
    if (entity is! Link) continue;
    String target;
    try {
      target = await entity.target();
    } on FileSystemException {
      continue; // An unrelated transient descriptor already closed.
    }
    expect(target, isNot(startsWith(path)));
  }
  final mappings = await File('/proc/self/maps').readAsString();
  expect(mappings, isNot(contains(path)));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0056_BASELINE');

  for (final platform in [TargetPlatform.linux, TargetPlatform.windows]) {
    test('local poster buffers preserve pixels and file lifecycles ($platform)', () async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final dir = await Directory.systemTemp.createTemp('poster-buffer-test-');
      addTearDown(() => dir.delete(recursive: true));
      const fs = LocalFileSystem();
      final stale = _MeasuredFile(fs.file('${dir.path}/غلاف stale.jpg'));
      final fresh = _MeasuredFile(fs.file('${dir.path}/غلاف fresh.jpg'));
      final before = _encoded(320, 480, 17);
      final after = _encoded(360, 540, 39);
      await stale.file.writeAsBytes(before, flush: true);
      await fresh.file.writeAsBytes(after, flush: true);
      final expected = [await _expected(before), await _expected(after)];

      final cache = _PosterCacheFixture();
      const url = 'https://unused.invalid/png-buffer';
      final provider = QueuedPosterImageProvider.withCache(
        url,
        cacheManager: cache,
      );
      final stream = provider.resolve(const ImageConfiguration());
      final frames = <ui.Image>[];
      final errors = <Object>[];
      final chunks = <int>[];
      final listener = ImageStreamListener(
        (info, _) {
          frames.add(info.image.clone());
          info.dispose();
        },
        onError: (error, _) => errors.add(error),
        onChunk: (event) => chunks.add(event.cumulativeBytesLoaded),
      );
      stream.addListener(listener);
      addTearDown(() {
        stream.removeListener(listener);
        for (final frame in frames) {
          frame.dispose();
        }
        imageCache
          ..clear()
          ..clearLiveImages();
      });

      cache.responses.add(
        FileInfo(stale, FileSource.Cache, DateTime(2001), url),
      );
      await _waitFor(() => frames.isNotEmpty || errors.isNotEmpty);
      expect(errors, isEmpty);
      expect(await _rgba(frames.single), expected.first);
      await _expectNoSourceHandle(stale.path);
      await stale.file.delete();

      cache.responses.add(const DownloadProgress(url, 100000, 32));
      cache.responses.add(
        FileInfo(fresh, FileSource.Online, DateTime(2100), url),
      );
      await _waitFor(() => frames.length == 2 || errors.isNotEmpty);
      expect(errors, isEmpty);
      expect(await _rgba(frames.last), expected.last);
      expect(chunks, [32]);
      expect(cache.progress, isTrue);
      await _expectNoSourceHandle(fresh.path);
      final moved = await fresh.file.rename('${dir.path}/moved.jpg');
      await moved.delete();
      // The first and replacement images are usable after their cache files
      // disappear, and their exact pixels did not rely on a retained mapping.
      expect(await _rgba(frames.first), expected.first);
      expect(await _rgba(frames.last), expected.last);
      final useDartBytes = baseline || platform == TargetPlatform.windows;
      expect((
        stale.dartReads,
        fresh.dartReads,
      ), useDartBytes ? (1, 1) : (0, 0));
      expect(
        stale.dartBytes + fresh.dartBytes,
        useDartBytes ? before.length + after.length : 0,
      );
      debugPrint(
        'ARTWORK_0056_LOCAL platform=$platform encoded=${before.length + after.length} dart=${stale.dartBytes + fresh.dartBytes}',
      );
      await cache.responses.close();
    });
  }

  test('missing local poster preserves the storage exception and evicts its pending key', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final dir = await Directory.systemTemp.createTemp(
      'missing-poster-buffer-test-',
    );
    addTearDown(() => dir.delete(recursive: true));
    final missing = _MeasuredFile(
      const LocalFileSystem().file('${dir.path}/missing.jpg'),
    );
    final cache = _PosterCacheFixture();
    const url = 'https://unused.invalid/missing';
    final provider = QueuedPosterImageProvider.withCache(
      url,
      cacheManager: cache,
    );
    final stream = provider.resolve(const ImageConfiguration());
    final failure = Completer<Object>();
    final listener = ImageStreamListener(
      (info, _) => info.dispose(),
      onError: (error, _) => failure.complete(error),
    );
    stream.addListener(listener);
    addTearDown(() => stream.removeListener(listener));
    cache.responses.add(
      FileInfo(missing, FileSource.Cache, DateTime(2100), url),
    );
    expect(
      await failure.future.timeout(const Duration(seconds: 9)),
      isA<FileSystemException>(),
    );
    expect(missing.dartReads, 1);
    expect(imageCache.statusForKey(provider).pending, isFalse);
    await cache.responses.close();
  });
}
