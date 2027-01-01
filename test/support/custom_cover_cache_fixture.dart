import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as package_file;
import 'package:flutter/foundation.dart' show listEquals, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as fixture_image;
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const stockCustomCoverCopy = bool.fromEnvironment('STOCK_CUSTOM_COVER_DISK_COPY');

bool nativeCustomCoverCopy(int budget) => !stockCustomCoverCopy && defaultTargetPlatform != TargetPlatform.windows && budget > 0 && budget < 1920;

class CoverFixturePaths extends PathProviderPlatform {
  CoverFixturePaths(this.root);
  final String root;
  @override Future<String?> getTemporaryPath() async => root;
  @override Future<String?> getApplicationSupportPath() async => root;
  @override Future<String?> getApplicationDocumentsPath() async => root;
}

class _ReadFile implements package_file.File {
  _ReadFile(this.delegate, this.onRead);
  final package_file.File delegate;
  final void Function(int) onRead;
  @override String get path => delegate.path;
  @override package_file.FileSystem get fileSystem => delegate.fileSystem;
  @override Future<Uint8List> readAsBytes() async {
    final bytes = await delegate.readAsBytes();
    onRead(bytes.length);
    return bytes;
  }
  @override dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// This is the original C12 real CacheManager read witness, now shared with
// the actual list/cover-picker route and recording encoded allocation bytes.
class MeasuredCoverCache extends CacheManager {
  MeasuredCoverCache(super.config);
  final reads = <String, int>{};
  final bytes = <String, int>{};
  final results = <String, int>{};
  final requests = <({String url, String? key, Map<String, String>? headers, bool progress})>[];
  void clearCounters() { reads.clear(); bytes.clear(); results.clear(); requests.clear(); }
  int count(String url) => requests.where((entry) => entry.url == url).length;
  (int, int, int, int) counts(String url) => (count(url), results[url] ?? 0, reads[url] ?? 0, bytes[url] ?? 0);
  @override
  Stream<FileResponse> getFileStream(String url, {String? key, Map<String, String>? headers, bool withProgress = false}) {
    requests.add((url: url, key: key, headers: headers, progress: withProgress));
    return super.getFileStream(url, key: key, headers: headers, withProgress: withProgress).map((response) {
      if (response is! FileInfo) return response;
      results.update(url, (count) => count + 1, ifAbsent: () => 1);
      return FileInfo(_ReadFile(response.file, (length) {
        reads.update(url, (count) => count + 1, ifAbsent: () => 1);
        bytes.update(url, (count) => count + length, ifAbsent: () => length);
      }), response.source, response.validTill, response.originalUrl, statusCode: response.statusCode);
    });
  }
}

Uint8List transparentCoverPng(int seed) {
  const width = 640, height = 960;
  final rgba = Uint8List(width * height * 4);
  var state = seed;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      if (x < 24 || x >= width - 24 || y < 24 || y >= height - 24) continue;
      final i = (y * width + x) * 4;
      state = (state * 1664525 + 1013904223) & 0xffffffff;
      rgba[i] = state >> 24; rgba[i + 1] = state >> 16; rgba[i + 2] = state >> 8;
      rgba[i + 3] = x < width ~/ 2 ? 255 : 64 + (state & 127);
    }
  }
  return fixture_image.encodePng(fixture_image.Image.fromBytes(width: width, height: height, bytes: rgba.buffer, order: fixture_image.ChannelOrder.rgba));
}

CachedNetworkImageProvider? coverFixtureSource(Widget w) {
  if (w is! OctoImage) return null;
  final image = w.image;
  final provider = image is ResizeImage ? image.imageProvider : image;
  return provider is CachedNetworkImageProvider ? provider : null;
}

void expectCoverProvider(OctoImage leaf, String url, int width) {
  final provider = coverFixtureSource(leaf)!;
  final stock = CachedNetworkImageProvider(url);
  expect(provider, stock); expect(stock, provider); expect(provider.hashCode, stock.hashCode);
  expect(provider.cacheManager, isNull); expect(provider.cacheKey, isNull); expect(provider.headers, isNull);
  expect(provider.maxWidth, isNull); expect(provider.maxHeight, isNull);
  expect(provider is QueuedPosterImageProvider, nativeCustomCoverCopy(width));
  if (provider is QueuedPosterImageProvider) expect(provider.reportProgress, isTrue);
  expect(leaf.image, isA<ResizeImage>());
  expect((leaf.image as ResizeImage).width, width);
  expect((leaf.image as ResizeImage).height, isNull);
  expect(leaf.fit, BoxFit.cover); expect(leaf.alignment, Alignment.center);
  expect(leaf.filterQuality, FilterQuality.low);
  expect(leaf.gaplessPlayback, isFalse);
  expect(leaf.fadeInDuration, const Duration(milliseconds: 500));
  expect(leaf.fadeOutDuration, const Duration(milliseconds: 1000));
  expect(leaf.fadeInCurve, Curves.easeIn); expect(leaf.fadeOutCurve, Curves.easeOut);
  expect(leaf.placeholderBuilder, isNotNull); expect(leaf.progressIndicatorBuilder, isNull);
}

Future<Uint8List> coverRgba(ui.Image image) async => Uint8List.sublistView((await image.toByteData(format: ui.ImageByteFormat.rawRgba))!);

Future<String> verifyCoverRgba(WidgetTester t, ui.Image image, Uint8List encoded, int budget) async {
  final result = (await t.runAsync(() async {
    final codec = await ui.instantiateImageCodec(encoded, targetWidth: budget, allowUpscaling: false);
    final expected = (await codec.getNextFrame()).image;
    try {
      final actual = await coverRgba(image);
      return (same: listEquals(actual, await coverRgba(expected)), size: (expected.width, expected.height), hash: sha256.convert(actual).toString());
    } finally { expected.dispose(); codec.dispose(); }
  }))!;
  expect((image.width, image.height), result.size);
  expect(result.same, isTrue, reason: 'Exact original premultiplied RGBA including transparency');
  return result.hash;
}

Future<String> coverFrameHash(WidgetTester t, Key key) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(key));
  return (await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try { return sha256.convert(await coverRgba(image)).toString(); }
    finally { image.dispose(); }
  }))!;
}
