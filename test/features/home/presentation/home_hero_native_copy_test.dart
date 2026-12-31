import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_hero_carousel.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as fs;
import 'package:flutter/foundation.dart' show debugPrintSynchronously, listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart' as cache;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:visibility_detector/visibility_detector.dart';

const _stock = bool.fromEnvironment('STOCK_HOME_HERO_DISK_COPY');
const _stockFallback = bool.fromEnvironment('STOCK_HERO_FALLBACK_COPY');
const _first = 'https://hero-copy.fixture.invalid/first.jpg';
const _next = 'https://hero-copy.fixture.invalid/next.jpg';
const _bad = 'https://hero-copy.fixture.invalid/bad.jpg';
const _poster = 'https://hero-copy.fixture.invalid/poster.jpg';
const _boundary = ValueKey('hero-copy-frame');
const _sourceWidth = 960;
const _sourceHeight = 540;

final class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override Future<String?> getTemporaryPath() async => root;
  @override Future<String?> getApplicationSupportPath() async => root;
}

final class _MeasuredFile extends fs.ForwardingFileSystemEntity<fs.File, File>
    with fs.ForwardingFile {
  _MeasuredFile(this.delegate, this.onRead);
  @override final fs.File delegate;
  final void Function(int) onRead;
  @override fs.FileSystem get fileSystem => delegate.fileSystem;
  @override fs.File wrapFile(File delegate) => _MeasuredFile(fileSystem.file(delegate.path), onRead);
  @override fs.Directory wrapDirectory(Directory delegate) => fileSystem.directory(delegate.path);
  @override fs.Link wrapLink(Link delegate) => fileSystem.link(delegate.path);
  @override Future<Uint8List> readAsBytes() async {
    final bytes = await delegate.readAsBytes();
    onRead(bytes.length);
    return bytes;
  }
}

final class _Reads implements cache.FileSystem {
  _Reads(this.delegate, this.heldFile, this.release);
  final cache.FileSystem delegate;
  final String heldFile;
  final Future<void> release;
  final opened = <String>[];
  final reads = <String, int>{};
  final bytes = <String, int>{};
  @override Future<fs.File> createFile(String name) async {
    opened.add(name);
    if (name == heldFile) await release;
    final file = await delegate.createFile(name);
    return _MeasuredFile(file, (length) {
      reads.update(name, (n) => n + 1, ifAbsent: () => 1);
      bytes.update(name, (n) => n + length, ifAbsent: () => length);
    });
  }
}

Uint8List _jpeg(int seed) {
  final data = Uint8List(_sourceWidth * _sourceHeight * 4);
  var state = seed;
  for (var i = 0; i < data.length; i += 4) {
    state = (state * 1664525 + 1013904223) & 0xffffffff;
    data[i] = state >> 24;
    data[i + 1] = state >> 16;
    data[i + 2] = state >> 8;
    data[i + 3] = 255;
  }
  return img.encodeJpg(img.Image.fromBytes(width: _sourceWidth, height: _sourceHeight, bytes: data.buffer, order: img.ChannelOrder.rgba), quality: 93);
}

MultimediaItem _item(String url, String title, {String poster = ''}) => MultimediaItem(
  title: title, url: 'https://hero-copy-title.invalid/${Uri.encodeComponent(title)}', posterUrl: poster, bannerUrl: url,
  description: 'رحلة طويلة من المدينة إلى الجبل', tags: const ['مغامرات', 'خيال'],
);
CachedNetworkImageProvider? _source(OctoImage leaf) {
  final image = leaf.image;
  final provider = image is ResizeImage ? image.imageProvider : image;
  return provider is CachedNetworkImageProvider ? provider : null;
}
Finder _leaf(String url) => find.byWidgetPredicate((w) => w is OctoImage && _source(w)?.url == url);
Finder _raw(String url) => find.descendant(of: _leaf(url), matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null));
Finder _owner(String url) => find.byWidgetPredicate((w) => w is FallbackPosterImage && w.imageUrl == url);
Future<void> _wait(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 240 && !ready(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8)));
    await tester.pump();
  }
  expect(ready(), isTrue, reason: 'Hero artwork did not finish the requested decode');
}
Future<Uint8List> _rgba(ui.Image image) async => Uint8List.sublistView((await image.toByteData(format: ui.ImageByteFormat.rawRgba))!);
Future<String> _paintHash(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_boundary));
  return (await tester.runAsync(() async {
    final painted = await boundary.toImage(pixelRatio: 1);
    try { return sha256.convert(await _rgba(painted)).toString(); }
    finally { painted.dispose(); }
  }))!;
}

void _expectProvider(WidgetTester tester, String url, int? budget, {required bool native, required bool primary}) {
  final leaf = tester.widget<OctoImage>(_leaf(url));
  final image = leaf.image;
  final provider = _source(leaf)!;
  final stock = CachedNetworkImageProvider(url, cacheManager: posterCacheManager);
  expect(provider, stock);
  expect(stock, provider);
  expect(provider.hashCode, stock.hashCode);
  expect(provider.cacheManager, same(posterCacheManager));
  expect(provider.cacheKey, isNull);
  expect(provider.headers, isNull);
  expect(provider is QueuedPosterImageProvider, native);
  if (provider is QueuedPosterImageProvider) expect(provider.reportProgress, !primary);
  expect(image is ResizeImage ? image.width : null, budget);
  expect(leaf.fit, BoxFit.cover);
  expect(leaf.alignment, Alignment.center);
  expect(leaf.filterQuality, FilterQuality.medium);
  expect(leaf.fadeInDuration, const Duration(milliseconds: 120));
  expect(leaf.fadeOutDuration, Duration.zero);
  expect(leaf.gaplessPlayback, primary);
  if (primary) {
    final owner = tester.widget<FallbackPosterImage>(_owner(url));
    expect(owner.quietNativeDisk, !_stock);
    expect(owner.memCacheWidth, budget);
    expect(owner.preferBanner, isTrue);
    expect(owner.reuseDecodedCache, isFalse);
  }
}

Future<String> _verify(WidgetTester tester, String url, Uint8List encoded, int? budget, {required bool native, required bool primary}) async {
  final expectedWidth = math.min(budget ?? _sourceWidth, _sourceWidth);
  await _wait(tester, () => _raw(url).evaluate().any((element) => (element.widget as RawImage).image?.width == expectedWidth));
  expect(_raw(url), findsOneWidget);
  _expectProvider(tester, url, budget, native: native, primary: primary);
  final leaf = tester.widget<OctoImage>(_leaf(url));
  final actualKey = await leaf.image.obtainKey(ImageConfiguration.empty);
  final expectedKey = await ResizeImage.resizeIfNeeded(budget, null, CachedNetworkImageProvider(url, cacheManager: posterCacheManager)).obtainKey(ImageConfiguration.empty);
  expect(actualKey, expectedKey);
  expect(actualKey.hashCode, expectedKey.hashCode);
  expect(imageCache.statusForKey(expectedKey).keepAlive, isTrue);
  final raw = tester.widget<RawImage>(_raw(url)).image!;
  final compared = (await tester.runAsync(() async {
    final codec = await ui.instantiateImageCodec(encoded, targetWidth: budget, allowUpscaling: false);
    final expected = (await codec.getNextFrame()).image;
    try {
      final bytes = await _rgba(raw), stock = await _rgba(expected);
      return (same: listEquals(bytes, stock), width: expected.width, height: expected.height, hash: sha256.convert(bytes).toString());
    } finally { expected.dispose(); codec.dispose(); }
  }))!;
  expect((raw.width, raw.height), (compared.width, compared.height));
  expect(compared.same, isTrue, reason: 'Exact original decode pixels');
  return compared.hash;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform originalPaths;
  final art = <String, Uint8List>{};
  final names = <String, String>{};
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('aw-hero-native-copy-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    art.addAll({_first: _jpeg(31), _next: _jpeg(32), _poster: _jpeg(33), _bad: Uint8List.fromList([1, 2, 3, 4])});
    for (final entry in art.entries) {
      await posterCacheManager.putFile(entry.key, entry.value, fileExtension: 'jpg', maxAge: const Duration(hours: 1));
      names[entry.key] = (await posterCacheManager.getFileFromCache(entry.key))!.file.path.split(Platform.pathSeparator).last;
    }
    final font = FontLoader('Readex Pro')..addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-Regular.ttf'));
    await font.load();
  });
  tearDownAll(() async {
    try {
      await posterCacheManager.dispose();
      await directory.delete(recursive: true);
    } finally { PathProviderPlatform.instance = originalPaths; }
  });

  for (final (platform, full) in const [
    (TargetPlatform.android, false),
    (TargetPlatform.iOS, false),
    (TargetPlatform.windows, false),
    (TargetPlatform.android, true),
  ]) {
    testWidgets('Real Hero banner copy and motion ($platform full=$full)', (tester) async {
      final native = !_stock && platform != TargetPlatform.windows && !full;
      final nativeFallback = native && !_stockFallback;
      final caseId = '${platform.name}-full=$full';
      tester.view.physicalSize = full ? const Size(1950, 2900) : const Size(585, 870);
      tester.view.devicePixelRatio = full ? 5 : 1.5;
      final originalFiles = posterCacheManager.store.fileSystem;
      final gate = Completer<void>();
      final work = _Reads(originalFiles, names[_first]!, gate.future);
      posterCacheManager.store.fileSystem = work;
      final oldQuality = highQualityArtwork.value;
      final oldFallback = artworkFallbackEnabled.value;
      final oldReachability = malArtworkUnreachable.value;
      final visibility = VisibilityDetectorController.instance;
      final oldVisibility = visibility.updateInterval;
      visibility.updateInterval = Duration.zero;
      highQualityArtwork.value = true;
      artworkFallbackEnabled.value = false;
      malArtworkUnreachable.value = false;
      imageCache..clear()..clearLiveImages();
      final movies = ValueNotifier<List<MultimediaItem>>([
        _item(_first, 'مدينة الورد'),
        if (!full) _item(_next, 'رحلة الغد'),
      ]);
      int? budget() => artworkDisplayDecodeWidth(
        paintedWidth: tester.view.physicalSize.width / tester.view.devicePixelRatio,
        devicePixelRatio: tester.view.devicePixelRatio,
        highQuality: highQualityArtwork.value,
        sizeHighQualityToDisplay: true,
      );
      void expectReads(String url, int copies) {
        final name = names[url]!;
        expect(work.opened.where((value) => value == name), isNotEmpty);
        expect(work.reads[name] ?? 0, copies, reason: '$caseId $url encoded reads');
        expect(work.bytes[name] ?? 0, copies * art[url]!.length);
      }
      Future<String> verify(String phase, String url, {bool primary = true}) async {
        final hash = await _verify(tester, url, art[url]!, budget(), native: primary ? native : nativeFallback, primary: primary);
        final name = names[url]!;
        final frame = tester.widget<RawImage>(_raw(url)).image!;
        debugPrintSynchronously('HERO_DISK_COPY $caseId $phase $url decoded=${frame.width}x${frame.height} reads=${work.reads[name] ?? 0} bytes=${work.bytes[name] ?? 0} rgba=$hash');
        return hash;
      }
      Future<void> paint(String phase) async => debugPrintSynchronously('HERO_DISK_FRAME $caseId $phase ${await _paintHash(tester)}');
      try {
        await tester.pumpWidget(ProviderScope(
          overrides: [deviceProfileProvider.overrideWith((_) async => const DeviceProfile())],
          child: MaterialApp(
            locale: const Locale('ar'), theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (_, child) => RepaintBoundary(key: _boundary, child: child),
            home: Scaffold(body: ValueListenableBuilder<List<MultimediaItem>>(
              valueListenable: movies, builder: (_, items, _) => HomeHeroCarousel(movies: items, onTap: (_) {}, onPlay: (_) {}),
            )),
          ),
        ));
        await _wait(tester, () => work.opened.contains(names[_first]!));
        expect(_owner(_first), findsOneWidget);
        _expectProvider(tester, _first, budget(), native: native, primary: true);
        expect(budget() == null, full);
        expect(_raw(_first), findsNothing);
        expect(work.reads[names[_first]] ?? 0, 0);
        expect(find.text('مدينة الورد'), findsOneWidget);
        await paint('held');
        gate.complete();
        await _wait(tester, () => _raw(_first).evaluate().length == 1);
        await tester.pump(const Duration(milliseconds: 160));
        await tester.pump();
        final firstHash = await verify('first', _first);
        expectReads(_first, native ? 0 : 1);
        await paint('first');
        if (!full) {
          final hero = find.byType(HomeHeroCarousel);
          await tester.fling(hero, const Offset(-220, 0), 1000);
          await tester.pump();
          await _wait(tester, () => _raw(_next).evaluate().length == 1);
          await tester.pump(const Duration(milliseconds: 176));
          expect(await verify('next-crossfade-old', _first), firstHash);
          final nextHash = await verify('next-crossfade-new', _next);
          await paint('next-crossfade');
          await tester.pump(const Duration(milliseconds: 256));
          await tester.pump();
          expect(_owner(_first), findsNothing);
          expect(await verify('next-settled', _next), nextHash);
          expect(find.text('رحلة الغد'), findsOneWidget);
          expectReads(_next, native ? 0 : 1);
          await paint('next-settled');

          await tester.fling(hero, const Offset(220, 0), 1000);
          await tester.pump();
          await _wait(tester, () => _raw(_first).evaluate().length == 1);
          await tester.pump(const Duration(milliseconds: 432));
          await tester.pump();
          expect(_owner(_next), findsNothing);
          expect(await verify('warm-back', _first), firstHash);
          expect(find.text('مدينة الورد'), findsOneWidget);
          expectReads(_first, native ? 0 : 1);
          expectReads(_next, native ? 0 : 1);
          await paint('warm-back');

          highQualityArtwork.value = false;
          await tester.pump();
          final width = math.min(budget()!, _sourceWidth);
          await _wait(tester, () => _raw(_first).evaluate().any((e) => (e.widget as RawImage).image?.width == width));
          await tester.pump(const Duration(milliseconds: 160));
          await tester.pump();
          await verify('standard', _first);
          expectReads(_first, native ? 0 : 2);
          await paint('standard');

        }
        // Actual last-resort poster after a corrupt primary banner; keep
        // its original progress-enabled poster namespace and exercise the
        // full-source and Windows paths as unchanged controls.
        movies.value = [_item(_bad, 'عنوان آخر', poster: _poster)];
        await tester.pump();
        await _wait(tester, () => _raw(_poster).evaluate().length == 1);
        await tester.pump(const Duration(milliseconds: 160));
        await tester.pump();
        expect(_owner(_bad), findsOneWidget);
        expect(_owner(_first), findsNothing);
        final posterHash = await verify('error-poster', _poster, primary: false);
        expectReads(_bad, native ? 0 : 1);
        expectReads(_poster, nativeFallback ? 0 : 1);
        expect(find.text('عنوان آخر'), findsOneWidget);
        final fallbackLeaf = tester.widget<OctoImage>(_leaf(_poster));
        // The old wrapper owns this exact key on the stock side.
        final fallbackKey = fallbackLeaf.key ?? tester.widget<CachedNetworkImage>(find.byKey(const ValueKey<String>('hero-fallback-$_poster'))).key;
        expect(fallbackKey, const ValueKey<String>('hero-fallback-$_poster'));
        String? previous;
        var stable = 0;
        for (var i = 0; i < 24 && stable < 3; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8)));
          await tester.pump(const Duration(milliseconds: 16));
          if (tester.binding.hasScheduledFrame || tester.binding.transientCallbackCount != 0) {
            previous = null; stable = 0; continue;
          }
          final hash = await _paintHash(tester);
          stable = hash == previous ? stable + 1 : 1;
          previous = hash;
        }
        expect(stable, 3, reason: 'settled full Hero error-poster frame');
        debugPrintSynchronously('HERO_DISK_FRAME $caseId error-poster $previous');
        final name = names[_poster]!;
        final badName = names[_bad]!;
        debugPrintSynchronously('C40_HERO_FALLBACK $caseId budget=${budget()} opens=${work.opened.where((entry) => entry == name).length} badOpens=${work.opened.where((entry) => entry == badName).length} reads=${work.reads[name] ?? 0} bytes=${work.bytes[name] ?? 0} rgba=$posterHash frame=$previous');
        expectReads(_poster, nativeFallback ? 0 : 1);
        expectReads(_bad, native ? 0 : 1);
      } finally {
        if (!gate.isCompleted) gate.complete();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        movies.dispose();
        posterCacheManager.store.fileSystem = originalFiles;
        visibility.notifyNow();
        visibility.updateInterval = oldVisibility;
        highQualityArtwork.value = oldQuality;
        artworkFallbackEnabled.value = oldFallback;
        malArtworkUnreachable.value = oldReachability;
        imageCache..clear()..clearLiveImages();
        tester.view.reset();
      }
    }, variant: TargetPlatformVariant.only(platform));
  }
}
