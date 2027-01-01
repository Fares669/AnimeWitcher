import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart'
    hide FileSystem;
import 'package:flutter_test/flutter_test.dart';

class _LocalFixtureCache extends BaseCacheManager {
  final responses = StreamController<FileResponse>();
  int deliveredFiles = 0;
  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) => responses.stream.map((event) {
    if (event is FileInfo) deliveredFiles++;
    return event;
  });
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LateFile implements File {
  _LateFile(this.file, {this.pending});
  final File file;
  final Future<Uint8List>? pending;
  int reads = 0;
  final readStarted = Completer<void>();
  @override
  FileSystem get fileSystem => file.fileSystem;
  @override
  String get path => file.path;
  @override
  Future<Uint8List> readAsBytes() {
    reads++;
    if (!readStarted.isCompleted) readStarted.complete();
    return pending ?? file.readAsBytes();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<Uint8List> _fixture() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const ui.Color(0xff4924a0), ui.BlendMode.src);
  final picture = recorder.endRecording();
  final frame = picture.toImageSync(2, 3);
  picture.dispose();
  try {
    final bytes = (await frame.toByteData(format: ui.ImageByteFormat.png))!;
    return Uint8List.sublistView(bytes);
  } finally {
    frame.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0075_BASELINE');

  for (final started in [false, true]) {
    test('discarded poster does not decode a late refresh (started: $started)', () async {
      final cache = _LocalFixtureCache();
      const url = 'https://fixture.invalid/stale-art';
      final provider = QueuedPosterImageProvider.withCache(
        url,
        cacheManager: cache,
        reportProgress: false,
      );
      final key = await provider.obtainKey(ImageConfiguration.empty);
      var decodes = 0;
      final completer = provider.loadImage(key, (buffer, {getTargetSize}) {
        decodes++;
        return ui.instantiateImageCodecFromBuffer(buffer);
      });
      var deliveredFrames = 0;
      final visible = Completer<void>();
      final listener = ImageStreamListener((info, _) async {
        try {
          expect((info.image.width, info.image.height), (2, 3));
          final rgba = (await info.image.toByteData())!;
          for (var offset = 0; offset < rgba.lengthInBytes; offset += 4) {
            expect(rgba.getUint32(offset), 0x4924a0ff);
          }
          deliveredFrames++;
          if (!visible.isCompleted) visible.complete();
        } catch (error, stack) {
          visible.completeError(error, stack);
        } finally {
          info.dispose();
        }
      });
      completer.addListener(listener);
      final fs = MemoryFileSystem();
      final bytes = await _fixture();
      final stale = fs.file('/stale')..writeAsBytesSync(bytes);
      final pending = Completer<Uint8List>();
      final late = _LateFile(
        fs.file('/refresh')..writeAsBytesSync(bytes),
        pending: started ? pending.future : null,
      );
      FileInfo info(File file, bool fresh) => FileInfo(
        file,
        fresh ? FileSource.Online : FileSource.Cache,
        DateTime(fresh ? 2099 : 2000),
        url,
      );
      cache.responses.add(info(stale, false));
      await visible.future.timeout(const Duration(seconds: 8));
      expect(decodes, 1);
      expect(deliveredFrames, 1);
      if (started) {
        cache.responses.add(info(late, true));
        await late.readStarted.future.timeout(const Duration(seconds: 8));
      }

      // No ImageCache keep-alive handle in this direct provider fixture.
      // Flutter can release the last decoder owner now.
      completer.removeListener(listener);
      if (started) {
        pending.complete(bytes);
      } else {
        cache.responses.add(info(late, true));
      }
      await cache.responses.close();
      for (var i = 0; i < 12; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(
        cache.deliveredFiles,
        2,
        reason: 'cache-manager refresh was drained',
      );
      expect(deliveredFrames, 1);
      expect(late.reads, baseline || started ? 1 : 0);
      expect(decodes, baseline ? 2 : 1);
      debugPrint(
        'ARTWORK_0075_LATE started=$started read=${late.reads} decode=${decodes - 1}',
      );
    });
  }

  for (final (status, samePath) in [(304, true), (200, true), (304, false)]) {
    test('a static refresh only reuses confirmed unchanged pixels '
        '(status: $status, same path: $samePath)', () async {
      final cache = _LocalFixtureCache();
      const url = 'https://fixture.invalid/revalidated-poster';
      final provider = QueuedPosterImageProvider.withCache(
        url,
        cacheManager: cache,
        reportProgress: false,
      );
      final key = await provider.obtainKey(ImageConfiguration.empty);
      final bytes = await _fixture();
      final fs = MemoryFileSystem();
      final cached = _LateFile(fs.file('/cached')..writeAsBytesSync(bytes));
      final refreshed = _LateFile(
        fs.file(samePath ? '/cached' : '/replacement')
          ..writeAsBytesSync(bytes),
      );
      var decodes = 0;
      final completer = provider.loadImage(key, (buffer, {getTargetSize}) {
        decodes++;
        return ui.instantiateImageCodecFromBuffer(buffer);
      });
      final frames = <(int, int)>[];
      final first = Completer<void>();
      final second = Completer<void>();
      final listener = ImageStreamListener((info, _) {
        frames.add((info.image.width, info.image.height));
        info.dispose();
        if (frames.length == 1) first.complete();
        if (frames.length == 2) second.complete();
      });
      completer.addListener(listener);
      addTearDown(() => completer.removeListener(listener));
      cache.responses.add(
        FileInfo(cached, FileSource.Cache, DateTime(2000), url),
      );
      await first.future.timeout(const Duration(seconds: 8));
      expect(cached.reads, 1);
      expect(decodes, 1);

      cache.responses.add(
        FileInfo(
          refreshed,
          FileSource.Online,
          DateTime(2099),
          url,
          statusCode: status,
        ),
      );
      final unchanged = status == 304 && samePath;
      if (!unchanged) {
        await second.future.timeout(const Duration(seconds: 8));
      }
      await cache.responses.close();
      await Future<void>.delayed(Duration.zero);
      expect(cache.deliveredFiles, 2, reason: 'disk refresh is drained');
      expect(refreshed.reads, unchanged ? 0 : 1);
      expect(decodes, unchanged ? 1 : 2);
      expect(frames, unchanged ? [(2, 3)] : [(2, 3), (2, 3)]);
    });
  }

  for (final readInProgress in [false, true]) {
    test(
      'discarded refresh failure preserves a newer same-key poster '
      '(read in progress: $readInProgress)',
      () async {
        const url = 'https://fixture.invalid/reopened-poster';
        final firstCache = _LocalFixtureCache();
        final first = QueuedPosterImageProvider.withCache(
          url,
          cacheManager: firstCache,
          reportProgress: false,
        );
        final key = await first.obtainKey(ImageConfiguration.empty);
        final fs = MemoryFileSystem();
        final png = fs.file('/poster.png')..writeAsBytesSync(await _fixture());

        // This older resolution has only a display listener, with no keepAlive
        // handle. A later resolution is free to take the same image cache key.
        final oldImage = first.loadImage(key, (buffer, {getTargetSize}) {
          return ui.instantiateImageCodecFromBuffer(buffer);
        });
        final oldVisible = Completer<void>();
        final oldListener = ImageStreamListener((info, _) {
          info.dispose();
          oldVisible.complete();
        }, onError: oldVisible.completeError);
        oldImage.addListener(oldListener);
        firstCache.responses.add(
          FileInfo(png, FileSource.Cache, DateTime(2000), url),
        );
        await oldVisible.future.timeout(const Duration(seconds: 8));

        final failedRead = Completer<Uint8List>();
        if (readInProgress) {
          final late = _LateFile(png, pending: failedRead.future);
          firstCache.responses.add(
            FileInfo(late, FileSource.Online, DateTime(2099), url),
          );
          await late.readStarted.future.timeout(const Duration(seconds: 8));
        }
        oldImage.removeListener(oldListener);

        final replacementCache = _LocalFixtureCache();
        final replacement = QueuedPosterImageProvider.withCache(
          url,
          cacheManager: replacementCache,
          reportProgress: false,
        );
        final stream = replacement.resolve(ImageConfiguration.empty);
        final replacementVisible = Completer<void>();
        final replacementListener = ImageStreamListener((info, _) {
          info.dispose();
          replacementVisible.complete();
        }, onError: replacementVisible.completeError);
        stream.addListener(replacementListener);
        addTearDown(() {
          stream.removeListener(replacementListener);
          imageCache.evict(key);
        });
        replacementCache.responses.add(
          FileInfo(png, FileSource.Cache, DateTime(2099), url),
        );
        await replacementVisible.future.timeout(const Duration(seconds: 8));
        expect(imageCache.statusForKey(key).keepAlive, isTrue);

        final error = StateError('old cache refresh failed');
        if (readInProgress) {
          failedRead.completeError(error);
        } else {
          firstCache.responses.addError(error);
        }
        await firstCache.responses.close();
        await replacementCache.responses.close();
        await Future<void>.delayed(Duration.zero);

        // The former completer cannot invalidate a valid decoded image now
        // owned by the new completer. Returning to this card stays a cache hit.
        expect(imageCache.statusForKey(key).keepAlive, isTrue);
        final revisited = replacement.resolve(ImageConfiguration.empty);
        expect(revisited.completer, same(stream.completer));
      },
    );
  }
}
