import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/features/manga/reader/subsampling/subsampling_scale_image_view.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

final class _Paths extends PathProviderPlatform {
  _Paths(this.primary, this.fallback);
  final Directory primary;
  final Directory fallback;
  int appCalls = 0;
  int temporaryCalls = 0;
  bool failPrimary = false;

  @override
  Future<String?> getApplicationCachePath() async {
    appCalls++;
    return failPrimary ? null : primary.path;
  }

  @override
  Future<String?> getTemporaryPath() async {
    temporaryCalls++;
    return fallback.path;
  }
}

final class _LegacyProvider extends ImageProvider<_LegacyProvider> {
  const _LegacyProvider(this.url);
  final String url;
  String get imageCacheFolderName => 'fixture-cache';

  @override
  Future<_LegacyProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);
}

void _prepare(Directory directory, String folder, String url, int width) {
  const height = 4;
  final bytes = Uint8List(54 + width * height * 4);
  final data = ByteData.sublistView(bytes)
    ..setUint16(0, 0x4d42, Endian.little)
    ..setUint32(2, bytes.length, Endian.little)
    ..setUint32(10, 54, Endian.little)
    ..setUint32(14, 40, Endian.little)
    ..setInt32(18, width, Endian.little)
    ..setInt32(22, -height, Endian.little)
    ..setUint16(26, 1, Endian.little)
    ..setUint16(28, 32, Endian.little);
  for (var index = 54; index < bytes.length; index += 4) {
    data.setUint32(index, 0xffc44212, Endian.little);
  }
  Directory('${directory.path}/$folder').createSync(recursive: true);
  final hash = md5.convert(utf8.encode(url));
  File('${directory.path}/$folder/$hash').writeAsBytesSync(bytes);
}

void main() {
  testWidgets(
    'a legacy image prefers application cache and retains temp fallback',
    (tester) async {
      final root = Directory.systemTemp.createTempSync('reader-legacy-cache');
      final app = Directory('${root.path}/app')..createSync();
      final temp = Directory('${root.path}/temp')..createSync();
      final paths = _Paths(app, temp);
      final original = PathProviderPlatform.instance;
      PathProviderPlatform.instance = paths;
      addTearDown(() async {
        await ffiImageDecoder.stop();
        PathProviderPlatform.instance = original;
        root.deleteSync(recursive: true);
      });

      const first = 'fixture://primary';
      const second = 'fixture://fallback';
      _prepare(app, 'fixture-cache', first, 4);
      _prepare(temp, 'fixture-cache', first, 6);
      _prepare(temp, 'cacheimagemanga', second, 8);

      Future<Size?> render(String url) async {
        Size? result;
        await tester.pumpWidget(
          MaterialApp(
            home: SubsamplingScaleImageView(
              key: ValueKey(url),
              image: _LegacyProvider(url),
              onImageLoaded: (width, height) =>
                  result = Size(width.toDouble(), height.toDouble()),
            ),
          ),
        );
        for (var n = 0; n < 80 && result == null; n++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 8)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        return result;
      }

      expect(await render(first), const Size(4, 4));
      expect((paths.appCalls, paths.temporaryCalls), (1, 0));
      paths.failPrimary = true;
      expect(await render(second), const Size(8, 4));
      expect((paths.appCalls, paths.temporaryCalls), (2, 1));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: !Platform.isLinux,
  );
}
