import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_hero_carousel.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_desktop_hero.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as fs;
import 'package:flutter/foundation.dart' show listEquals, debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart' as cache;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:visibility_detector/visibility_detector.dart';
import '../../../support/test_fonts.dart';

const _stock = bool.fromEnvironment('STOCK_CLEAR_LOGO_DISK');
const _root = ValueKey('paired-clear-logo-frame');
const _origin = 'https://clear-logo-copy.fixture.invalid';
const _wide = '$_origin/wide.png', _tall = '$_origin/tall.png';
const _wideSize = Size(1600, 560), _tallSize = Size(700, 1400);

final class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override Future<String?> getTemporaryPath() async => root;
  @override Future<String?> getApplicationSupportPath() async => root;
}

final class _MeasuredFile extends fs.ForwardingFileSystemEntity<fs.File, File> with fs.ForwardingFile {
  _MeasuredFile(this.delegate, this.onRead);
  @override final fs.File delegate;
  final void Function(int) onRead;
  @override fs.FileSystem get fileSystem => delegate.fileSystem;
  @override fs.File wrapFile(File delegate) => _MeasuredFile(fileSystem.file(delegate.path), onRead);
  @override fs.Directory wrapDirectory(Directory delegate) => fileSystem.directory(delegate.path);
  @override fs.Link wrapLink(Link delegate) => fileSystem.link(delegate.path);
  @override Future<Uint8List> readAsBytes() async {
    final data = await delegate.readAsBytes();
    onRead(data.length);
    return data;
  }
}
final class _DrawerReads implements cache.FileSystem {
  _DrawerReads(this.delegate, this.gates);
  final cache.FileSystem delegate;
  final Map<String, Completer<void>> gates;
  final opened = <String>[];
  final reads = <String, int>{};
  final bytes = <String, int>{};
  @override Future<fs.File> createFile(String name) async {
    opened.add(name);
    final gate = gates[name];
    if (gate != null) await gate.future;
    final file = await delegate.createFile(name);
    return _MeasuredFile(file, (length) {
      reads.update(name, (n) => n + 1, ifAbsent: () => 1);
      bytes.update(name, (n) => n + length, ifAbsent: () => length);
    });
  }
}
CachedNetworkImageProvider? _source(OctoImage leaf) {
  final p = leaf.image;
  final source = p is ResizeImage ? p.imageProvider : p;
  return source is CachedNetworkImageProvider ? source : null;
}
Future<void> _wait(WidgetTester t, bool Function() ready, String stage, {String Function()? diagnostics}) async {
  var polls = 0;
  for (; polls < 250 && !ready(); polls++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8)));
    await t.pump();
  }
  debugPrintSynchronously('CLEAR_LOGO_READY $stage ready=${ready()} polls=$polls ${diagnostics?.call() ?? ''}');
  expect(ready(), isTrue, reason: stage);
}
Future<Uint8List> _rgba(ui.Image image) async => Uint8List.sublistView((await image.toByteData(format: ui.ImageByteFormat.rawRgba))!);
Future<String> _paint(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_root));
  return (await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try { return sha256.convert(await _rgba(image)).toString(); }
    finally { image.dispose(); }
  }))!;
}

Uint8List _png(Size dimensions, int seed) {
  final width = dimensions.width.toInt(), height = dimensions.height.toInt();
  final pixels = Uint8List(width * height * 4);
  var state = seed;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      if (x < width ~/ 10 || x >= width * 9 ~/ 10 || y < height ~/ 10 || y >= height * 9 ~/ 10) continue;
      state = (state * 1664525 + 1013904223) & 0xffffffff;
      final i = 4 * (y * width + x);
      pixels[i] = state >> 24;
      pixels[i + 1] = state >> 16;
      pixels[i + 2] = state >> 8;
      pixels[i + 3] = x < width ~/ 2 ? 255 : 64 + (state & 127);
    }
  }
  return img.encodePng(img.Image.fromBytes(width: width, height: height, bytes: pixels.buffer, order: img.ChannelOrder.rgba));
}
Finder _leaf(String url) => find.byWidgetPredicate((w) => w is OctoImage && _source(w)?.url == url);
Finder _raw(String url) => find.descendant(of: _leaf(url), matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null));
void _expectProvider(OctoImage leaf, String url, {int? width, int? height, required bool native, required bool home}) {
  final source = _source(leaf)!;
  final stock = CachedNetworkImageProvider(url);
  expect(source, stock); expect(stock, source); expect(source.hashCode, stock.hashCode);
  expect(source.cacheManager, isNull); expect(source.cacheKey, isNull); expect(source.headers, isNull);
  expect(source.maxWidth, isNull); expect(source.maxHeight, isNull);
  expect(source is QueuedPosterImageProvider, native);
  if (source is QueuedPosterImageProvider) expect(source.reportProgress, isTrue);
  final resized = leaf.image;
  expect(resized is ResizeImage ? resized.width : null, width);
  expect(resized is ResizeImage ? resized.height : null, height);
  expect(leaf.fit, BoxFit.contain);
  expect(leaf.alignment, home ? Alignment.bottomCenter : AlignmentDirectional.centerStart);
  expect(leaf.filterQuality, FilterQuality.low);
  expect(leaf.fadeInDuration, const Duration(milliseconds: 500));
  expect(leaf.fadeOutDuration, const Duration(milliseconds: 1000));
  expect(leaf.gaplessPlayback, isFalse);
  expect(leaf.progressIndicatorBuilder, isNull);
  expect(leaf.placeholderBuilder, isNotNull); expect(leaf.errorBuilder, isNotNull);
}
Future<String> _verify(WidgetTester t, String url, Uint8List encoded, Size sourceSize, {int? width, int? height, required bool native, required bool home}) async {
  final targetWidth = math.min(sourceSize.width.toInt(), width ?? sourceSize.width.toInt());
  final targetHeight = math.min(sourceSize.height.toInt(), height ?? sourceSize.height.toInt());
  await _wait(t, () => _raw(url).evaluate().length == 1 && (height != null ? t.widget<RawImage>(_raw(url)).image?.height == targetHeight : t.widget<RawImage>(_raw(url)).image?.width == targetWidth), 'decode $url $width x $height');
  final leaf = t.widget<OctoImage>(_leaf(url));
  _expectProvider(leaf, url, width: width, height: height, native: native, home: home);
  final key = await ResizeImage.resizeIfNeeded(width, height, CachedNetworkImageProvider(url)).obtainKey(ImageConfiguration.empty);
  final actualKey = await leaf.image.obtainKey(ImageConfiguration.empty);
  expect(actualKey, key); expect(actualKey.hashCode, key.hashCode);
  expect(PaintingBinding.instance.imageCache.statusForKey(key).keepAlive, isTrue);
  final raw = t.widget<RawImage>(_raw(url));
  final actual = raw.image!;
  final box = t.getSize(_raw(url));
  final rendered = applyBoxFit(BoxFit.contain, Size(actual.width.toDouble(), actual.height.toDouble()), box).destination;
  final expectedFit = applyBoxFit(BoxFit.contain, sourceSize, box).destination;
  expect(rendered.width, closeTo(expectedFit.width, .75));
  expect(rendered.height, closeTo(expectedFit.height, .75));
  final compared = (await t.runAsync(() async {
    final codec = await ui.instantiateImageCodec(encoded, targetWidth: width, targetHeight: height, allowUpscaling: false);
    final reference = (await codec.getNextFrame()).image;
    try {
      final pixels = await _rgba(actual), expected = await _rgba(reference);
      bool partialAlpha = false;
      for (var i = 3; i < pixels.length; i += 4) { if (pixels[i] > 0 && pixels[i] < 255) { partialAlpha = true; break; } }
      return (same: listEquals(pixels, expected), width: reference.width, height: reference.height, edge: pixels[3], alpha: partialAlpha, hash: sha256.convert(pixels).toString());
    } finally {reference.dispose(); codec.dispose();}
  }))!;
  expect((actual.width, actual.height), (compared.width, compared.height));
  expect(compared.same, isTrue, reason: 'exact premultiplied alpha/RGBA decode');
  expect(compared.edge, 0, reason: 'transparent margin remains transparent');
  expect(compared.alpha, isTrue, reason: 'translucent logo pixels retained');
  return compared.hash;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform originalPaths;
  late cache.BaseCacheManager originalCache;
  late cache.CacheManager manager;
  final art = <String, Uint8List>{};
  final names = <String, String>{};
  var network = 0;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('aw-clear-logo-copy-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    originalCache = CachedNetworkImageProvider.defaultCacheManager;
    await originalCache.getFileFromCache('aw-clear-logo-default-probe');
    manager = cache.CacheManager(cache.Config('aw_clear_logo_pair', repo: cache.JsonCacheInfoRepository(databaseName: 'aw_clear_logo_pair'), fileService: cache.HttpFileService(httpClient: MockClient((request) async {
      network++; return http.Response('unexpected network; fixture owns a fresh cache file', 404);
    }))));
    CachedNetworkImageProvider.defaultCacheManager = manager;
    art[_wide] = _png(_wideSize, 81);
    art[_tall] = _png(_tallSize, 82);
    for (final entry in art.entries) {
      await manager.putFile(entry.key, entry.value, fileExtension: 'png', maxAge: const Duration(hours: 1));
      names[entry.key] = (await manager.getFileFromCache(entry.key))!.file.path.split(Platform.pathSeparator).last;
    }
    final fonts = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      fonts.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await fonts.load();
    await TestFonts.loadFamily('MaterialIcons', [TestFonts.materialFont('MaterialIcons-Regular.otf')]);
  });
  tearDownAll(() async {
    CachedNetworkImageProvider.defaultCacheManager = originalCache;
    try { await manager.dispose(); await directory.delete(recursive: true); }
    finally { PathProviderPlatform.instance = originalPaths; }
  });
  for (final (platform, full) in const [
    (TargetPlatform.android, false), (TargetPlatform.iOS, false),
    (TargetPlatform.windows, false), (TargetPlatform.android, true),
  ]) {
    testWidgets('Home and Details clear logo native copy parity ($platform full=$full)', (t) async {
      final tag = '${platform.name}-full=$full';
      expect(CachedNetworkImageProvider.defaultCacheManager, same(manager));
      final oldQuality = highQualityArtwork.value, oldLookup = artworkFallbackEnabled.value, oldReach = malArtworkUnreachable.value;
      highQualityArtwork.value = true; artworkFallbackEnabled.value = false; malArtworkUnreachable.value = false;
      final visibility = VisibilityDetectorController.instance;
      final oldVisibility = visibility.updateInterval;
      visibility.updateInterval = Duration.zero;
      final imageCache = PaintingBinding.instance.imageCache;
      imageCache..clear()..clearLiveImages();
      final desktop = platform == TargetPlatform.windows;
      final compactLandscape = platform == TargetPlatform.android && !full;
      final logical = desktop ? const Size(1280, 800) : compactLandscape ? const Size(844, 390) : const Size(390, 844);
      final slot = compactLandscape ? const Size(220, 88) : const Size(300, 140);
      t.view
        ..physicalSize = logical * 2
        ..devicePixelRatio = 2;
      final ratio = ValueNotifier<double>(full ? 7 : 2);
      final beforeNetwork = network;
      final badHome = '$_origin/bad-home-$tag.png', badDetails = '$_origin/bad-details-$tag.png';
      final oldFiles = manager.store.fileSystem;
      final gates = <String, Completer<void>>{};
      final work = _DrawerReads(oldFiles, gates);
      Future<void> seed(String url, Uint8List encoded) async {
        await t.runAsync(() async {
          manager.store.fileSystem = oldFiles;
          try {
            art[url] = encoded;
            await manager.putFile(url, encoded, fileExtension: 'png', maxAge: const Duration(hours: 1));
            names[url] = (await manager.getFileFromCache(url))!.file.path.split(Platform.pathSeparator).last;
          } finally { manager.store.fileSystem = work; }
        });
      }
      ({int pathOpens, int reads, int bytes}) disk(String url) => (
        pathOpens: work.opened.where((v) => v == names[url]).length,
        reads: work.reads[names[url]] ?? 0, bytes: work.bytes[names[url]] ?? 0,
      );
      bool native({int? width, int? height}) => !_stock && platform != TargetPlatform.windows && (width != null || height != null);
      Completer<void> hold(String url) {
        final gate = Completer<void>(); gates[names[url]!] = gate; return gate;
      }
      void assertIo(String phase, String url, ({int pathOpens, int reads, int bytes}) before, {required bool cold, int? width, int? height}) {
        final after = disk(url);
        final opens = after.pathOpens - before.pathOpens, reads = after.reads - before.reads, bytes = after.bytes - before.bytes;
        if (cold) { expect(opens, greaterThan(0)); } else { expect(opens, 0); }
        final copies = cold && !native(width: width, height: height) ? 1 : 0;
        expect(reads, copies, reason: '$tag $phase $url encoded Dart copies');
        expect(bytes, copies * art[url]!.length);
        debugPrintSynchronously('CLEAR_LOGO_IO $tag $phase $url opens=$opens reads=$reads bytes=$bytes');
      }
      Future<String> verify(String label, String url, Size dimensions, {int? width, int? height, required bool home}) async {
        final hash = await _verify(t, url, art[url]!, dimensions, width: width, height: height, native: native(width: width, height: height), home: home);
        final image = t.widget<RawImage>(_raw(url)).image!;
        final box = t.getSize(_raw(url));
        if (home) { expect(box, slot); } else { expect(box.height, desktop ? 96.0 : 56.0); }
        debugPrintSynchronously('CLEAR_LOGO_PIXELS $tag $label $url decoded=${image.width}x${image.height} display=${box.width}x${box.height} rgba=$hash');
        return hash;
      }
      Future<String> frame(String stage) async { final hash = await _paint(t); debugPrintSynchronously('CLEAR_LOGO_FRAME $tag $stage $hash'); return hash; }
      Future<void> settle() async { await t.pump(const Duration(milliseconds: 1200)); await t.pumpAndSettle(); }
      int? homeWidth() => artworkDisplayDecodeWidth(paintedWidth: slot.width, devicePixelRatio: ratio.value, highQuality: highQualityArtwork.value, sizeHighQualityToDisplay: true);
      int detailsHeight() => ((desktop ? 96 : 56) * ratio.value * 1.25).ceil();
      MultimediaItem item(String title, String url, int identity) => MultimediaItem(title: title, url: '$_origin/title/$identity', posterUrl: '', logoUrl: url, contentType: MultimediaContentType.anime);
      final first = item('مدينة البحر', _wide, 1), next = item('رحلة الغد', _tall, 2);
      final movies = ValueNotifier<List<MultimediaItem>>([first, next]);
      final details = ValueNotifier(first);
      HeroCarouselController? controller;
      ImageStream? badStream;
      ImageStreamListener? badListener;
      var badErrors = 0, badImages = 0;
      void observeError(String url) {
        badErrors = badImages = 0;
        final leaf = t.widget<OctoImage>(_leaf(url));
        final config = createLocalImageConfiguration(t.element(_leaf(url)));
        final observed = leaf.image.resolve(config);
        final listener = ImageStreamListener((info, _) {badImages++; info.dispose();}, onError: (Object error, StackTrace? _) {badErrors++;});
        badStream = observed; badListener = listener;
        observed.addListener(listener);
        expect(leaf.image.resolve(config).completer, same(observed.completer));
      }
      void stopObserving() {badStream!.removeListener(badListener!); badStream = null; badListener = null;}
      Widget host(Widget page) => ProviderScope(overrides: [deviceProfileProvider.overrideWith((_) async => DeviceProfile(isDesktopOS: desktop))], child: MaterialApp(
        debugShowCheckedModeBanner: false, locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates, supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette).copyWith(platform: platform),
        builder: (context, child) => RepaintBoundary(key: _root, child: ValueListenableBuilder<double>(valueListenable: ratio, builder: (_, dpr, _) => MediaQuery(data: MediaQuery.of(context).copyWith(devicePixelRatio: dpr, disableAnimations: true), child: child!))),
        home: Scaffold(body: page),
      ));
      try {
        await seed(badHome, Uint8List.fromList([1,2,3,4]));
        await seed(badDetails, Uint8List.fromList([5,6,7,8]));
        final beforeWide = disk(_wide);
        final held = hold(_wide);
        await t.pumpWidget(host(ValueListenableBuilder<List<MultimediaItem>>(valueListenable: movies, builder: (_, list, _) => HomeHeroCarousel(movies: list, onTap: (_) {}, onPlay: (_) {}, onControllerReady: (c) => controller = c))));
        await _wait(t, () => disk(_wide).pathOpens > beforeWide.pathOpens && _leaf(_wide).evaluate().length == 1 && controller != null, '$tag held Home clear logo');
        final hqWidth = homeWidth();
        expect(hqWidth == null, full);
        _expectProvider(t.widget<OctoImage>(_leaf(_wide)), _wide, width: hqWidth, native: native(width: hqWidth), home: true);
        expect(_raw(_wide), findsNothing);
        expect(t.getSize(_leaf(_wide)), slot);
        expect(find.descendant(of: _leaf(_wide), matching: find.text(first.title)), findsNothing);
        expect(disk(_wide).reads, beforeWide.reads);
        await frame('home-held');
        held.complete();
        final firstHash = await verify('home-wide', _wide, _wideSize, width: hqWidth, home: true);
        await t.pump(); await t.pump(const Duration(milliseconds: 250));
        await frame('home-fade-mid');
        await settle(); await frame('home-wide');
        assertIo('home-wide', _wide, beforeWide, cold: true, width: hqWidth);
        final beforeTall = disk(_tall);
        controller!.nextPage(); await t.pump();
        await verify('home-tall', _tall, _tallSize, width: hqWidth, home: true);
        await settle();
        expect(_leaf(_wide), findsNothing);
        assertIo('home-tall', _tall, beforeTall, cold: true, width: hqWidth);
        await frame('home-tall');
        final warmWide = disk(_wide);
        controller!.previousPage(); await t.pump(); await settle();
        expect(await verify('home-back', _wide, _wideSize, width: hqWidth, home: true), firstHash);
        expect(_leaf(_tall), findsNothing);
        assertIo('home-back', _wide, warmWide, cold: false, width: hqWidth);
        await frame('home-back');
        final standardBefore = disk(_wide);
        highQualityArtwork.value = false; await t.pump();
        final standardWidth = homeWidth();
        expect(standardWidth, isNot(hqWidth));
        await verify('home-standard', _wide, _wideSize, width: standardWidth, home: true);
        await settle();
        assertIo('home-standard', _wide, standardBefore, cold: true, width: standardWidth);
        await frame('home-standard');
        final hqBefore = disk(_wide);
        highQualityArtwork.value = true; await t.pump(); await settle();
        expect(await verify('home-high-return', _wide, _wideSize, width: hqWidth, home: true), firstHash);
        assertIo('home-high-return', _wide, hqBefore, cold: false, width: hqWidth);
        await frame('home-high-return');
        final brokenTitle = 'العنوان عند تعذر الشعار';
        final broken = item(brokenTitle, badHome, 1);
        final badBefore = disk(badHome);
        final heldBad = hold(badHome);
        movies.value = [broken]; await t.pump();
        await _wait(t, () => disk(badHome).pathOpens > badBefore.pathOpens && _leaf(badHome).evaluate().length == 1, '$tag held broken Home logo');
        expect(_leaf(_wide), findsNothing);
        expect(_raw(badHome), findsNothing);
        expect(find.descendant(of: _leaf(badHome), matching: find.text(brokenTitle)), findsNothing);
        _expectProvider(t.widget<OctoImage>(_leaf(badHome)), badHome, width: hqWidth, native: native(width: hqWidth), home: true);
        observeError(badHome); heldBad.complete();
        await _wait(t, () => badErrors > 0, '$tag Home actual corrupt decode');
        expect((badErrors, badImages), (1,0)); stopObserving(); await settle();
        expect(_raw(badHome), findsNothing);
        expect(find.descendant(of: _leaf(badHome), matching: find.text(brokenTitle)), findsOneWidget);
        assertIo('home-corrupt', badHome, badBefore, cold: true, width: hqWidth);
        await frame('home-corrupt');
        final restoreBefore = disk(_wide);
        movies.value = [first]; await t.pump(); await settle();
        expect(await verify('home-restore', _wide, _wideSize, width: hqWidth, home: true), firstHash);
        assertIo('home-restore', _wide, restoreBefore, cold: false, width: hqWidth);
        await seed(badHome, art[_tall]!);
        final retryBefore = disk(badHome);
        movies.value = [broken]; await t.pump();
        await verify('home-repaired-same-url', badHome, _tallSize, width: hqWidth, home: true);
        await settle();
        assertIo('home-repaired-same-url', badHome, retryBefore, cold: true, width: hqWidth);
        await frame('home-repaired-same-url');
        await t.pumpWidget(const SizedBox.shrink()); await t.pump();
        final beforeDetails = disk(_wide);
        final heldDetails = hold(_wide);
        await t.pumpWidget(host(ValueListenableBuilder<MultimediaItem>(valueListenable: details, builder: (_, current, _) => DetailsDesktopHero(
          displayItem: current, details: current, detailsState: AsyncData<MultimediaItem?>(current), isMovie: false, itemUrl: current.url, compact: !desktop, onRefresh: () async {},
        ))));
        await _wait(t, () => disk(_wide).pathOpens > beforeDetails.pathOpens && _leaf(_wide).evaluate().length == 1, '$tag held Details clear logo');
        final originalHeight = detailsHeight();
        _expectProvider(t.widget<OctoImage>(_leaf(_wide)), _wide, height: originalHeight, native: native(height: originalHeight), home: false);
        expect(_raw(_wide), findsNothing);
        expect(find.descendant(of: _leaf(_wide), matching: find.text(first.title)), findsOneWidget);
        expect(disk(_wide).reads, beforeDetails.reads);
        await frame('details-held');
        heldDetails.complete();
        final detailsHash = await verify('details-wide', _wide, _wideSize, height: originalHeight, home: false);
        await settle();
        assertIo('details-wide', _wide, beforeDetails, cold: true, height: originalHeight);
        await frame('details-wide');
        final qualityBefore = disk(_wide);
        highQualityArtwork.value = false; await t.pump(); await settle();
        expect(await verify('details-quality', _wide, _wideSize, height: originalHeight, home: false), detailsHash);
        assertIo('details-quality', _wide, qualityBefore, cold: false, height: originalHeight);
        highQualityArtwork.value = true; await t.pump(); await settle();
        await frame('details-quality');
        final oldRatio = ratio.value;
        final dprBefore = disk(_wide);
        ratio.value = oldRatio + 1; await t.pump();
        final taller = detailsHeight();
        expect(taller, greaterThan(originalHeight));
        await verify('details-dpr', _wide, _wideSize, height: taller, home: false);
        await settle();
        assertIo('details-dpr', _wide, dprBefore, cold: true, height: taller);
        await frame('details-dpr');
        final returnBefore = disk(_wide);
        ratio.value = oldRatio; await t.pump(); await settle();
        expect(await verify('details-dpr-return', _wide, _wideSize, height: originalHeight, home: false), detailsHash);
        assertIo('details-dpr-return', _wide, returnBefore, cold: false, height: originalHeight);
        await frame('details-dpr-return');
        final detailsBroken = item('عنوان التفاصيل عند عدم توفر الشعار', badDetails, 1);
        final detailsBadBefore = disk(badDetails);
        final detailsBadGate = hold(badDetails);
        details.value = detailsBroken; await t.pump();
        await _wait(t, () => disk(badDetails).pathOpens > detailsBadBefore.pathOpens && _leaf(badDetails).evaluate().length == 1, '$tag held broken Details logo');
        expect(_leaf(_wide), findsNothing);
        expect(_raw(badDetails), findsNothing);
        expect(find.descendant(of: _leaf(badDetails), matching: find.text(detailsBroken.title)), findsOneWidget);
        _expectProvider(t.widget<OctoImage>(_leaf(badDetails)), badDetails, height: originalHeight, native: native(height: originalHeight), home: false);
        observeError(badDetails); detailsBadGate.complete();
        await _wait(t, () => badErrors > 0, '$tag actual corrupt Details decode');
        expect((badErrors,badImages), (1,0)); stopObserving(); await settle();
        expect(_raw(badDetails), findsNothing);
        expect(find.descendant(of: _leaf(badDetails), matching: find.text(detailsBroken.title)), findsOneWidget);
        assertIo('details-corrupt', badDetails, detailsBadBefore, cold: true, height: originalHeight);
        await frame('details-corrupt');
        final goodAgain = disk(_wide);
        details.value = first; await t.pump(); await settle();
        expect(await verify('details-restore', _wide, _wideSize, height: originalHeight, home: false), detailsHash);
        assertIo('details-restore', _wide, goodAgain, cold: false, height: originalHeight);
        await frame('details-restore');
        await seed(badDetails, art[_tall]!);
        final detailsRetry = disk(badDetails);
        details.value = detailsBroken; await t.pump();
        await verify('details-repaired-same-url', badDetails, _tallSize, height: originalHeight, home: false);
        await settle();
        assertIo('details-repaired-same-url', badDetails, detailsRetry, cold: true, height: originalHeight);
        await frame('details-repaired-same-url');
        expect(network, beforeNetwork, reason: 'fresh cached logos need no HTTP');
        expect(t.takeException(), isNull);
      } finally {
        for (final gate in gates.values) {if (!gate.isCompleted) gate.complete();}
        if (badStream != null && badListener != null) badStream!.removeListener(badListener!);
        await t.pumpWidget(const SizedBox.shrink()); await t.pump();
        movies.dispose(); details.dispose(); ratio.dispose();
        manager.store.fileSystem = oldFiles;
        visibility.notifyNow(); visibility.updateInterval = oldVisibility;
        highQualityArtwork.value = oldQuality; artworkFallbackEnabled.value = oldLookup; malArtworkUnreachable.value = oldReach;
        imageCache..clear()..clearLiveImages();
        t.view.reset();
      }
    }, variant: TargetPlatformVariant.only(platform));
  }
}
