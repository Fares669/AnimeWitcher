import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/utils/image_utils.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

final class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;

  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

Uint8List _png(int width, int height) {
  final random = math.Random(831);
  final bytes = Uint8List(width * height * 3);
  for (var i = 0; i < bytes.length; i++) {
    bytes[i] = random.nextInt(256);
  }
  return img.encodePng(
    img.Image.fromBytes(width: width, height: height, bytes: bytes.buffer),
    level: 2,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform oldPaths;
  late Uint8List landscape;
  final requests = <String, int>{};
  final allowRefresh = Completer<void>();
  final refreshRequested = Completer<void>();

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('orientation_local_');
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    landscape = _png(705, 452);
    await http.runWithClient(
      () async => posterCacheManager.getFileFromCache('setup'),
      () => MockClient.streaming((request, _) async {
        final name = request.url.path;
        requests.update(name, (n) => n + 1, ifAbsent: () => 1);
        if (name == '/stale') {
          refreshRequested.complete();
          await allowRefresh.future;
        }
        final bytes = name == '/broken'
            ? Uint8List.fromList([42, 34, 19, 0, 0, 2])
            : landscape;
        Stream<List<int>> deliver() async* {
          final step = (bytes.length / 12).ceil();
          for (var from = 0; from < bytes.length; from += step) {
            yield Uint8List.sublistView(
              bytes,
              from,
              math.min(from + step, bytes.length),
            );
            await Future<void>.delayed(const Duration(milliseconds: 3));
          }
        }

        return http.StreamedResponse(
          deliver(),
          200,
          contentLength: bytes.length,
          headers: const {
            'content-type': 'image/png',
            'cache-control': 'max-age=3600',
          },
        );
      }),
    );
  });

  void clearDecoded() => imageCache
    ..clear()
    ..clearLiveImages();

  tearDownAll(() async {
    clearDecoded();
    if (!allowRefresh.isCompleted) allowRefresh.complete();
    await posterCacheManager.dispose();
    PathProviderPlatform.instance = oldPaths;
    await directory.delete(recursive: true);
  });

  const origin = 'https://unused.invalid';
  test(
    'native orientation shares data and omits only unconsumed progress',
    () async {
      const path = '/chunked';
      const url = '$origin$path';
      debugPrint('ARTWORK_0082_COLD_BEGIN encoded=${landscape.length}');
      expect(await ImageUtils.isImagePortrait(url), isFalse);
      debugPrint('ARTWORK_0082_COLD_END');
      expect(requests[path], 1);
      expect(imageCache.currentSize, 1);
      clearDecoded();
      debugPrint('ARTWORK_0082_WARM_BEGIN');
      expect(await ImageUtils.isImagePortrait(url), isFalse);
      debugPrint('ARTWORK_0082_WARM_END');
      expect(requests[path], 1);
      expect(imageCache.currentSize, 1);
      clearDecoded();
    },
  );

  test(
    'stale marker first answers from disk before background revalidation',
    () async {
      const path = '/stale';
      const url = '$origin$path';
      await posterCacheManager.putFile(
        url,
        _png(43, 62),
        maxAge: const Duration(seconds: -30),
        fileExtension: 'png',
      );
      final pending = ImageUtils.isImagePortrait(url);
      try {
        expect(await pending.timeout(const Duration(seconds: 10)), isTrue);
        await refreshRequested.future.timeout(const Duration(seconds: 10));
      } finally {
        allowRefresh.complete();
      }
      await posterCacheManager
          .getSingleFile(url)
          .timeout(const Duration(seconds: 10));
      final info = await posterCacheManager.getFileFromCache(url);
      expect(await info!.file.length(), landscape.length);
      clearDecoded();
      expect(await ImageUtils.isImagePortrait(url), isFalse);
      expect(requests[path], 1);
      clearDecoded();
    },
  );

  test(
    'bad file defaults to portrait without a retained decoded marker',
    () async {
      expect(await ImageUtils.isImagePortrait('$origin/broken'), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(imageCache.currentSize, 0);
      expect(requests['/broken'], 1);
    },
  );

  test('Windows keeps its pinned file API for orientation markers', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      debugPrint('ARTWORK_0082_WINDOWS_BEGIN');
      expect(await ImageUtils.isImagePortrait('$origin/windows'), isFalse);
      debugPrint('ARTWORK_0082_WINDOWS_END');
      expect(requests['/windows'], 1);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      clearDecoded();
    }
  });
}
