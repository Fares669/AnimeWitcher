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
}
