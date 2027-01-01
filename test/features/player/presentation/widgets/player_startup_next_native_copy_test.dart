import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/player/presentation/widgets/episode_frame_readiness_builder.dart';
import 'package:animewitcher/features/player/presentation/widgets/episode_startup_artwork.dart';
import 'package:animewitcher/features/player/presentation/widgets/episode_watch_page.dart';
import 'package:animewitcher/features/player/presentation/widgets/next_episode_overlay.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/thumbnail_error_placeholder.dart';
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
import 'package:image/image.dart' as img;
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import '../../../../support/test_fonts.dart';
import '../../../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('STOCK_STARTUP_NEXT_DISK');
const _root = ValueKey('startup-next-art-frame');
const _origin = 'https://startup-next-copy.fixture.invalid';
const _still = '$_origin/still.jpg', _fallback = '$_origin/fallback.jpg', _badStill = '$_origin/bad-still.jpg';
const _next = '$_origin/next.jpg', _badNext = '$_origin/bad-next.jpg';
const _sourceW = 1280, _sourceH = 720;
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
Uint8List _photo(int seed) {
  final rgba = Uint8List(_sourceW * _sourceH * 4);
  var value = seed;
  for (var i = 0; i < rgba.length; i += 4) {
    value = (value * 1664525 + 1013904223) & 0xffffffff;
    rgba[i] = value >> 24;
    rgba[i + 1] = value >> 16;
    rgba[i + 2] = value >> 8;
    rgba[i + 3] = 255;
  }
  return img.encodeJpg(img.Image.fromBytes(width: _sourceW, height: _sourceH, bytes: rgba.buffer, order: img.ChannelOrder.rgba), quality: 93);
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
  debugPrintSynchronously('START_NEXT_READY $stage ready=${ready()} polls=$polls ${diagnostics?.call() ?? ''}');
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
class _Storage extends MemoryStorageService {
  @override List<Map<String,dynamic>> getWatchHistory() => const [];
  @override int getEpisodePosition(String url, {String? mainUrl, int? season, int? episode}) => 0;
  @override int getEpisodeDuration(String url, {String? mainUrl, int? season, int? episode}) => 0;
}
Finder _leaf(String url) => find.byWidgetPredicate((w) => w is OctoImage && _source(w)?.url == url);
// Assign each RawImage to its nearest OctoImage, never an outer placeholder.
Finder _raw(String url) => find.byElementPredicate((element) {
  final w = element.widget;
  if (w is! RawImage || w.image == null) return false;
  OctoImage? owner;
  element.visitAncestorElements((e) {
    if (e.widget is! OctoImage) return true;
    owner = e.widget as OctoImage;
    return false;
  });
  return owner != null && _source(owner!)?.url == url;
});
int? _width(OctoImage leaf) => leaf.image is ResizeImage ? (leaf.image as ResizeImage).width : null;
void _assertLeaf(OctoImage leaf, String url, int? budget, bool native, {required bool startup}) {
  final provider = _source(leaf)!;
  final stock = CachedNetworkImageProvider(url);
  expect(provider, stock);
  expect(stock, provider);
  expect(provider.hashCode, stock.hashCode);
  expect(provider.cacheManager, isNull);
  expect(provider.cacheKey, isNull);
  expect(provider.headers, isNull);
  expect(provider is QueuedPosterImageProvider, native);
  if (provider is QueuedPosterImageProvider) expect(provider.reportProgress, isTrue);
  expect(_width(leaf), budget);
  expect(leaf.fit, BoxFit.cover);
  expect(leaf.alignment, Alignment.center);
  expect(leaf.filterQuality, startup ? FilterQuality.low : FilterQuality.medium);
  expect(leaf.width, startup ? double.infinity : null);
  expect(leaf.height, startup ? double.infinity : null);
  expect(leaf.fadeInDuration, startup ? Duration.zero : const Duration(milliseconds: 500));
  expect(leaf.fadeOutDuration, startup ? Duration.zero : const Duration(milliseconds: 1000));
  expect(leaf.gaplessPlayback, isFalse);
  expect(leaf.progressIndicatorBuilder, isNull);
  expect(leaf.placeholderBuilder, isNotNull);
  expect(leaf.errorBuilder, isNotNull);
}
Future<String> _verify(WidgetTester t, String url, Uint8List encoded, int? budget, bool native, {required bool startup}) async {
  final width = math.min(_sourceW, budget ?? _sourceW);
  await _wait(t, () => _raw(url).evaluate().length == 1 && t.widget<RawImage>(_raw(url)).image?.width == width, 'decode $url width=$width');
  expect(_leaf(url), findsOneWidget);
  final leaf = t.widget<OctoImage>(_leaf(url));
  _assertLeaf(leaf, url, budget, native, startup: startup);
  final originalKey = await ResizeImage.resizeIfNeeded(budget, null, CachedNetworkImageProvider(url)).obtainKey(ImageConfiguration.empty);
  final actualKey = await leaf.image.obtainKey(ImageConfiguration.empty);
  expect(actualKey, originalKey);
  expect(actualKey.hashCode, originalKey.hashCode);
  expect(PaintingBinding.instance.imageCache.statusForKey(originalKey).keepAlive, isTrue);
  final image = t.widget<RawImage>(_raw(url)).image!;
  final result = (await t.runAsync(() async {
    final codec = await ui.instantiateImageCodec(encoded, targetWidth: budget, allowUpscaling: false);
    final stock = (await codec.getNextFrame()).image;
    try { final actual = await _rgba(image), reference = await _rgba(stock); return (same: listEquals(actual, reference), width: stock.width, height: stock.height, hash: sha256.convert(actual).toString()); }
    finally { stock.dispose(); codec.dispose(); }
  }))!;
  expect((image.width, image.height), (result.width, result.height));
  expect(result.same, isTrue, reason: 'exact decoded RGBA reference');
  return result.hash;
}
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform originalPaths;
  final art = <String, Uint8List>{};
  final names = <String, String>{};
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('aw-start-next-art-copy-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    final fonts = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      fonts.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await fonts.load();
    await TestFonts.loadFamily('MaterialIcons', [TestFonts.materialFont('MaterialIcons-Regular.otf')]);
    for (final (index, url) in [_still, _fallback, _next].indexed) { art[url] = _photo(71 + index); }
    art[_badStill] = Uint8List.fromList([1, 2, 3, 4]);
    art[_badNext] = Uint8List.fromList([5, 6, 7, 8]);
    final manager = cache.DefaultCacheManager();
    for (final entry in art.entries) {
      await manager.putFile(entry.key, entry.value, fileExtension: 'jpg', maxAge: const Duration(hours: 1));
      names[entry.key] = (await manager.getFileFromCache(entry.key))!.file.path.split(Platform.pathSeparator).last;
    }
  });
  tearDownAll(() async {
    try { await cache.DefaultCacheManager().dispose(); await directory.delete(recursive: true); }
    finally { PathProviderPlatform.instance = originalPaths; }
  });
  for (final (platform, full, tv, quality) in const [
    (TargetPlatform.android, false, true, true),
    (TargetPlatform.iOS, false, false, false),
    (TargetPlatform.windows, false, false, true),
    (TargetPlatform.android, true, false, true),
  ]) {
    testWidgets('Actual startup and next prompt artwork native disk parity ($platform full=$full tv=$tv quality=$quality)', (t) async {
      final tag = '${platform.name}-full=$full-tv=$tv-quality=$quality';
      final manager = cache.DefaultCacheManager();
      expect(CachedNetworkImageProvider.defaultCacheManager, same(manager));
      final gates = <String, Completer<void>>{};
      final oldFiles = manager.store.fileSystem;
      final work = _DrawerReads(oldFiles, gates);
      manager.store.fileSystem = work;
      final oldQuality = highQualityArtwork.value;
      highQualityArtwork.value = quality;
      final imageCache = PaintingBinding.instance.imageCache;
      imageCache..clear()..clearLiveImages();
      t.view.physicalSize = const Size(844, 390);
      t.view.devicePixelRatio = 1;
      const cutout = FakeViewPadding(left: 44, right: 44);
      t.view
        ..padding = cutout
        ..viewPadding = cutout;
      final dpr = full ? 8.0 : 1.0;
      final expanded = ValueNotifier(false);
      final still = ValueNotifier<String?>(_still);
      final videoSize = ValueNotifier<Size>(Size.zero);
      final promptOpen = ValueNotifier(false);
      final nextUrl = ValueNotifier<String?>(_next);
      final focus = FocusNode(debugLabel: 'paired-next-play');
      final storage = _Storage();
      final item = MultimediaItem(title: 'رحلة الفجر', url: 'https://startup-next-copy.fixture.invalid/title', posterUrl: '');
      ImageStream? badStream;
      ImageStreamListener? badListener;
      var badErrors = 0, badImages = 0;
      int opens(String url) => work.opened.where((name) => name == names[url]).length;
      int reads(String url) => work.reads[names[url]] ?? 0;
      int bytes(String url) => work.bytes[names[url]] ?? 0;
      bool native(int? budget) => !_stock && platform != TargetPlatform.windows && budget != null;
      final openWitness = <String, ({int keys,int pathOpens})>{};
      void assertCopies(String url, int actualColdKeys, int? budget) {
        final actualOpens = opens(url);
        final previous = openWitness[url];
        if (previous == null) {
          expect(actualColdKeys, 1);
          expect(actualOpens, greaterThanOrEqualTo(1), reason: '$tag $url real cached file path observed');
        } else if (previous.keys == actualColdKeys) {
          expect(actualOpens, previous.pathOpens, reason: '$tag $url same decoded key must not repeat disk metadata lookup');
        } else {
          expect(actualColdKeys, previous.keys + 1);
          expect(actualOpens, greaterThan(previous.pathOpens), reason: '$tag $url distinct cold key opened real cache path');
        }
        openWitness[url] = (keys: actualColdKeys, pathOpens: actualOpens);
        final count = native(budget) ? 0 : actualColdKeys;
        expect(reads(url), count, reason: '$tag $url encoded Dart copies');
        expect(bytes(url), count * art[url]!.length);
        debugPrintSynchronously('START_NEXT_ADMISSION $tag $url keys=$actualColdKeys pathOpens=$actualOpens reads=${reads(url)} bytes=${bytes(url)}');
      }
      Completer<void> hold(String url) {
        final gate = Completer<void>();
        gates[names[url]!] = gate;
        return gate;
      }
      int? budgetFor(double paintedWidth) => artworkDisplayDecodeWidth(paintedWidth: paintedWidth, devicePixelRatio: dpr, highQuality: quality, sizeHighQualityToDisplay: true);
      int? startupBudget() => budgetFor(t.widget<EpisodeArtworkViewport>(find.byType(EpisodeArtworkViewport)).width);
      Future<String> verify(String phase, String url, int? budget, {required bool startup}) async {
        final result = await _verify(t, url, art[url]!, budget, native(budget), startup: startup);
        final image = t.widget<RawImage>(_raw(url)).image!;
        final size = t.getSize(_raw(url));
        expect(size.width, greaterThan(0));
        expect(size.height, greaterThan(0));
        debugPrintSynchronously('START_NEXT_COPY $tag $phase $url decoded=${image.width}x${image.height} display=${size.width}x${size.height} pathOpens=${opens(url)} reads=${reads(url)} bytes=${bytes(url)} rgba=$result');
        return result;
      }
      Future<String> frame(String phase) async {
        final hash = await _paint(t);
        debugPrintSynchronously('START_NEXT_FRAME $tag $phase $hash');
        return hash;
      }
      void observeError(String url) {
        badErrors = badImages = 0;
        final leaf = t.widget<OctoImage>(_leaf(url));
        final config = createLocalImageConfiguration(t.element(_leaf(url)));
        final observed = leaf.image.resolve(config);
        final listener = ImageStreamListener((info, _) { badImages++; info.dispose(); }, onError: (Object error, StackTrace? _) { badErrors++; });
        badStream = observed;
        badListener = listener;
        observed.addListener(listener);
        expect(leaf.image.resolve(config).completer, same(observed.completer));
      }
      void releaseError() {
        badStream!.removeListener(badListener!);
        badStream = null;
        badListener = null;
      }
      Widget host(Widget page) => MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette).copyWith(platform: platform),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(devicePixelRatio: dpr), child: child!),
        home: RepaintBoundary(key: _root, child: page),
      );
      Widget startupPage() => ProviderScope(
        overrides: [storageServiceProvider.overrideWithValue(storage)],
        child: host(
          EpisodeFrameReadinessBuilder(
            videoViewSize: videoSize,
            hasMediaKitFrame: false,
            builder: (_, hasFrame) => ValueListenableBuilder<bool>(
              valueListenable: expanded,
              builder: (_, fullscreen, _) => EpisodeWatchPage(
                item: item, episodes: const [], current: null, expanded: fullscreen,
                player: hasFrame
                  ? const ColoredBox(key: ValueKey('actual-frame-ready'), color: Color(0xff42659a))
                  : ValueListenableBuilder<String?>(
                      valueListenable: still,
                      builder: (_, url, _) => EpisodeStartupArtwork(still: url, fallback: _fallback)),
                onPlay: (_) {},
              ),
            ),
          ),
        ),
      );
      try {
        final held = hold(_still);
        await t.pumpWidget(startupPage());
        await t.pump();
        await _wait(t, () => opens(_still) > 0 && _leaf(_still).evaluate().length == 1 && _raw(_fallback).evaluate().length == 1, '$tag held startup fallback');
        final inline = startupBudget();
        expect(inline == null, full);
        _assertLeaf(t.widget<OctoImage>(_leaf(_still)), _still, inline, native(inline), startup: true);
        expect(_raw(_still), findsNothing);
        expect(reads(_still), 0);
        final fallbackHash = await verify('startup-held-fallback', _fallback, inline, startup: true);
        assertCopies(_fallback, 1, inline);
        await frame('startup-held-fallback');
        held.complete();
        final inlineHash = await verify('startup-cold', _still, inline, startup: true);
        await t.pumpAndSettle();
        assertCopies(_still, 1, inline);
        final inlineFrame = await frame('startup-cold');

        final oldLeaf = t.widget<OctoImage>(_leaf(_still));
        final priorStillOpens = opens(_still);
        final heldFull = hold(_still);
        expanded.value = true;
        await t.pump();
        final fullscreen = startupBudget();
        final artLeaf = t.widget<OctoImage>(_leaf(_still));
        _assertLeaf(artLeaf, _still, fullscreen, native(fullscreen), startup: true);
        for (var i = 0; i < 6; i++) {
          await t.pump(const Duration(milliseconds: 35));
          expect(t.widget<OctoImage>(_leaf(_still)), same(artLeaf));
        }
        if (fullscreen != inline) {
          expect(artLeaf, isNot(same(oldLeaf)));
          await _wait(t, () => opens(_still) > priorStillOpens && _raw(_fallback).evaluate().length == 1, '$tag held fullscreen fallback');
          await verify('startup-fullscreen-held-fallback', _fallback, fullscreen, startup: true);
          assertCopies(_fallback, 2, fullscreen);
          expect(_raw(_still), findsNothing);
          heldFull.complete();
          await verify('startup-fullscreen', _still, fullscreen, startup: true);
          assertCopies(_still, 2, fullscreen);
        } else {
          heldFull.complete();
          expect(await verify('startup-fullscreen', _still, fullscreen, startup: true), inlineHash);
          assertCopies(_still, 1, inline);
        }
        await t.pumpAndSettle();
        await frame('startup-fullscreen');
        expanded.value = false;
        await t.pumpAndSettle();
        expect(startupBudget(), inline);
        expect(await verify('startup-warm-return', _still, inline, startup: true), inlineHash);
        assertCopies(_still, fullscreen == inline ? 1 : 2, inline);
        expect(await frame('startup-warm-return'), inlineFrame);
        assertCopies(_fallback, fullscreen == inline ? 1 : 2, inline);

        final badGate = hold(_badStill);
        still.value = _badStill;
        await t.pump();
        await _wait(t, () => opens(_badStill) > 0 && _raw(_fallback).evaluate().length == 1, '$tag changed startup still held');
        _assertLeaf(t.widget<OctoImage>(_leaf(_badStill)), _badStill, inline, native(inline), startup: true);
        expect(_leaf(_still), findsNothing);
        expect(_raw(_badStill), findsNothing);
        expect(await verify('startup-changed-held', _fallback, inline, startup: true), fallbackHash);
        assertCopies(_fallback, fullscreen == inline ? 1 : 2, inline);
        observeError(_badStill);
        badGate.complete();
        await _wait(t, () => badErrors > 0, '$tag corrupt startup still');
        expect((badErrors, badImages), (1, 0));
        releaseError();
        await t.pumpAndSettle();
        expect(_raw(_badStill), findsNothing);
        expect(await verify('startup-corrupt-fallback', _fallback, inline, startup: true), fallbackHash);
        assertCopies(_fallback, fullscreen == inline ? 1 : 2, inline);
        assertCopies(_badStill, 1, inline);
        await frame('startup-corrupt-fallback');
        still.value = _still;
        await t.pumpAndSettle();
        expect(await verify('startup-restored', _still, inline, startup: true), inlineHash);
        assertCopies(_still, fullscreen == inline ? 1 : 2, inline);
        expect(await frame('startup-restored'), inlineFrame);
        videoSize.value = const Size(1280, 720);
        await t.pumpAndSettle();
        expect(find.byType(EpisodeStartupArtwork), findsNothing);
        expect(find.byKey(const ValueKey('actual-frame-ready')), findsOneWidget);
        expect(_leaf(_still), findsNothing);
        expect(_leaf(_fallback), findsNothing);
        await frame('first-frame-ready');
        videoSize.value = Size.zero;
        await t.pumpAndSettle();
        expect(await verify('startup-frame-recovery', _still, inline, startup: true), inlineHash);
        assertCopies(_still, fullscreen == inline ? 1 : 2, inline);
        await frame('startup-frame-recovery');
        videoSize.value = const Size(1280, 720);
        await t.pumpAndSettle();
        await t.pumpWidget(const SizedBox.shrink());
        await t.pump();
        t.view
          ..padding = const FakeViewPadding()
          ..viewPadding = const FakeViewPadding();
        final widePrompt = tv || platform == TargetPlatform.windows;
        t.view.physicalSize = widePrompt ? const Size(1280, 800) : const Size(430, 780);
        const nextTitle = 'الفصل الثاني: الطريق';
        var played = 0, dismissed = 0;
        final heldNext = hold(_next);
        await t.pumpWidget(host(Scaffold(body: PlayerLtr(child: Stack(fit: StackFit.expand, children: [
          const ColoredBox(color: Color(0xff213552)),
          ValueListenableBuilder<bool>(valueListenable: promptOpen, builder: (_, open, _) => open
            ? ValueListenableBuilder<String?>(valueListenable: nextUrl, builder: (_, url, _) => NextEpisodeOverlay(
                animeTitle: 'رحلة الفجر', nextEpisodeTitle: nextTitle, nextEpisodeNumber: 2, nextEpisodeRuntime: 1440,
                nextEpisodePosterUrl: url, isTv: tv, focusNode: tv ? focus : null, isPlaying: false,
                onPlayNext: () { played++; promptOpen.value = false; },
                onDismiss: () { dismissed++; promptOpen.value = false; },
              ))
            : const SizedBox.shrink()),
        ])))));
        await t.pumpAndSettle();
        expect(find.byType(NextEpisodeOverlay), findsNothing);
        expect(opens(_next), 0);
        promptOpen.value = true;
        await t.pump();
        await t.pump(const Duration(milliseconds: 500));
        await _wait(t, () => opens(_next) > 0 && _leaf(_next).evaluate().length == 1, '$tag next cache held');
        final nextBudget = budgetFor(t.getSize(_leaf(_next)).width);
        expect(nextBudget == null, full);
        _assertLeaf(t.widget<OctoImage>(_leaf(_next)), _next, nextBudget, native(nextBudget), startup: false);
        expect(_raw(_next), findsNothing);
        expect(reads(_next), 0);
        expect(find.descendant(of: _leaf(_next), matching: find.byType(CircularProgressIndicator)), findsOneWidget);
        expect(find.text('24m'), findsOneWidget);
        await frame('next-held-spinner');
        heldNext.complete();
        // Keep fake time frozen during I/O; observe the same fade interval.
        final nextHash = await verify('next-cold', _next, nextBudget, startup: false);
        await t.pump();
        await t.pump(const Duration(milliseconds: 250));
        final middle = await frame('next-fade-mid');
        await t.pump(const Duration(milliseconds: 1200));
        await t.pumpAndSettle();
        expect(find.descendant(of: _leaf(_next), matching: find.byType(CircularProgressIndicator)), findsNothing);
        assertCopies(_next, 1, nextBudget);
        final coldFrame = await frame('next-cold');
        expect(middle, isNot(coldFrame), reason: 'actual intermediate fade painting');
        final playLabel = AppLocalizations.of(t.element(find.byType(NextEpisodeOverlay)))!.playNow.toUpperCase();
        final play = find.text(widePrompt ? playLabel : nextTitle).hitTestable();
        expect(play, findsOneWidget);
        if (tv) {
          focus.requestFocus();
          await t.pumpAndSettle();
          expect(focus.hasPrimaryFocus, isTrue);
          await t.sendKeyEvent(LogicalKeyboardKey.enter);
        } else {
          await t.tap(play);
        }
        await t.pumpAndSettle();
        expect(played, 1);
        expect(find.byType(NextEpisodeOverlay), findsNothing);
        expect(_leaf(_next), findsNothing);
        promptOpen.value = true;
        await t.pumpAndSettle();
        expect(await verify('next-warm-reopen', _next, nextBudget, startup:false), nextHash);
        assertCopies(_next, 1, nextBudget);
        await frame('next-warm-reopen');

        final badNextGate = hold(_badNext);
        nextUrl.value = _badNext;
        await t.pump();
        await _wait(t, () => opens(_badNext) > 0 && _leaf(_badNext).evaluate().length == 1, '$tag changed next cache held');
        _assertLeaf(t.widget<OctoImage>(_leaf(_badNext)), _badNext, nextBudget, native(nextBudget), startup:false);
        await t.pump(const Duration(milliseconds: 1200));
        await t.pump();
        expect(_leaf(_next), findsNothing);
        expect(_raw(_badNext), findsNothing);
        expect(find.descendant(of: _leaf(_badNext), matching: find.byType(CircularProgressIndicator)), findsOneWidget);
        observeError(_badNext);
        badNextGate.complete();
        await _wait(t, () => badErrors > 0, '$tag corrupt next');
        expect((badErrors, badImages), (1, 0));
        releaseError();
        await t.pumpAndSettle();
        expect(_raw(_badNext), findsNothing);
        expect(find.descendant(of: _leaf(_badNext), matching: find.byType(ThumbnailErrorPlaceholder)), findsOneWidget);
        assertCopies(_badNext, 1, nextBudget);
        await frame('next-corrupt');
        nextUrl.value = _next;
        await t.pumpAndSettle();
        expect(await verify('next-restored', _next, nextBudget, startup:false), nextHash);
        assertCopies(_next, 1, nextBudget);
        expect(find.text('24m'), findsOneWidget);
        await frame('next-restored');
        final closeLabel = MaterialLocalizations.of(t.element(find.byType(NextEpisodeOverlay))).closeButtonTooltip;
        final close = (widePrompt ? find.text(closeLabel.toUpperCase()) : find.byTooltip(closeLabel)).hitTestable();
        expect(close, findsOneWidget);
        await t.tap(close);
        await t.pumpAndSettle();
        expect(dismissed, 1);
        expect(find.byType(NextEpisodeOverlay), findsNothing);
        expect(t.takeException(), isNull);
      } finally {
        for (final gate in gates.values) { if (!gate.isCompleted) gate.complete(); }
        if (badStream != null && badListener != null) badStream!.removeListener(badListener!);
        await t.pumpWidget(const SizedBox.shrink());
        await t.pump();
        expanded.dispose(); still.dispose(); videoSize.dispose(); promptOpen.dispose(); nextUrl.dispose(); focus.dispose();
        manager.store.fileSystem = oldFiles;
        highQualityArtwork.value = oldQuality;
        imageCache..clear()..clearLiveImages();
        t.view.reset();
      }
    }, variant: TargetPlatformVariant.only(platform));
  }
}
