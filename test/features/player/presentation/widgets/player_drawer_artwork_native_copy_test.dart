import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_side_panel.dart';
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
import 'package:image/image.dart' as img;
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import '../../../../support/test_fonts.dart';

const _stock = bool.fromEnvironment('STOCK_DRAWER_ART_COPY');
const _root = ValueKey('drawer-art-copy-frame');
const _origin = 'https://drawer-art-copy.fixture.invalid';
const _shared = '$_origin/shared.jpg', _third = '$_origin/third.jpg', _bad = '$_origin/bad.jpg';
const _far1 = '$_origin/far1.jpg', _far2 = '$_origin/far2.jpg', _far3 = '$_origin/far3.jpg';
const _healthy = [_shared, _third, _far1, _far2, _far3];
const _sourceW = 960, _sourceH = 540;

final class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override Future<String?> getTemporaryPath() async => root;
  @override Future<String?> getApplicationSupportPath() async => root;
}

class _Player extends PlayerController {
  _Player(this.show, this.anchor);
  final MultimediaItem show;
  final Episode anchor;
  @override PlayerState build() => PlayerState(activeEpisodeUrl: anchor.url, uiPhase: const PlaybackUiPhase(kind: PlaybackUiPhaseKind.idle));
  @override MultimediaItem get multimediaItem => show;
  @override Episode get currentEpisode => anchor;
  @override String get currentEpisodeUrl => anchor.url;
}
class _Details extends DetailsController {
  @override DetailsState build(String itemUrl) => const DetailsState();
}
class _Downloads extends DownloadsNotifier {
  @override Future<List<DownloadItem>> build() async => const [];
}
class _Files extends DownloadedFiles {
  @override Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {}
}
class _History extends Fake implements HistoryRepository {
  @override ({int position, int duration}) getEpisodeTimeline(String url, {String? mainUrl, int? season, int? episode}) => (position: episode == 1 ? 25 : 0, duration: 100);
}
class _Watched extends Fake implements EpisodeWatchRepository {
  bool firstWatched = false;
  @override bool isWatched(String mainUrl, Episode episode) => firstWatched && episode.episode == 1;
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
// The sliver deliberately keeps more mounted rows than it paints. Inspect
// every mounted decode for copy/backing metrics; test visibility separately.
Finder _leaf(String url, {bool skipOffstage = false}) =>
    find.byWidgetPredicate((w) => w is OctoImage && _source(w)?.url == url,
        skipOffstage: skipOffstage);
Finder _raw(String url, {bool skipOffstage = false}) => find.descendant(
    of: _leaf(url, skipOffstage: skipOffstage),
    matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null,
        skipOffstage: skipOffstage),
    skipOffstage: skipOffstage);
Future<void> _wait(WidgetTester t, bool Function() ready, String stage, {String Function()? diagnostics}) async {
  var polls = 0;
  for (; polls < 250 && !ready(); polls++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8)));
    await t.pump();
  }
  debugPrintSynchronously('DRAWER_ART_READY $stage ready=${ready()} polls=$polls ${diagnostics?.call() ?? ''}');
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
void _assertLeaf(OctoImage leaf, String url, int? budget, bool native) {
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
  final p = leaf.image;
  expect(p is ResizeImage ? p.width : null, budget);
  expect(leaf.fit, BoxFit.cover);
  expect(leaf.alignment, Alignment.center);
  expect(leaf.filterQuality, FilterQuality.medium);
  expect(leaf.fadeInDuration, Duration.zero);
  expect(leaf.fadeOutDuration, Duration.zero);
  expect(leaf.gaplessPlayback, isFalse);
  expect(leaf.progressIndicatorBuilder, isNull);
  expect(leaf.placeholderBuilder, isNotNull);
  expect(leaf.errorBuilder, isNotNull);
}
Future<String> _verify(WidgetTester t, String url, Uint8List encoded, int? budget, bool native, int copies) async {
  final width = math.min(_sourceW, budget ?? _sourceW);
  await _wait(t, () {
    final leaves = _raw(url).evaluate().toList();
    return leaves.length == copies && leaves.every((e) => (e.widget as RawImage).image?.width == width);
  }, 'decode $url width=$width copies=$copies');
  expect(_leaf(url), findsNWidgets(copies));
  final frames = t.widgetList<RawImage>(_raw(url)).map((w) => w.image!).toList();
  final originalKey = await ResizeImage.resizeIfNeeded(budget, null, CachedNetworkImageProvider(url)).obtainKey(ImageConfiguration.empty);
  for (final leaf in t.widgetList<OctoImage>(_leaf(url))) {
    _assertLeaf(leaf, url, budget, native);
    final actualKey = await leaf.image.obtainKey(ImageConfiguration.empty);
    expect(actualKey, originalKey);
    expect(actualKey.hashCode, originalKey.hashCode);
  }
  expect(PaintingBinding.instance.imageCache.statusForKey(originalKey).keepAlive, isTrue);
  for (var i = 0; i < copies; i++) {
    expect(t.getSize(_raw(url).at(i)), const Size(104, 58));
    expect(frames[i].isCloneOf(frames.first), isTrue, reason: 'same URL/size has one decoded backing');
  }
  final result = (await t.runAsync(() async {
    final codec = await ui.instantiateImageCodec(encoded, targetWidth: budget, allowUpscaling: false);
    final stock = (await codec.getNextFrame()).image;
    try {
      final actual = await _rgba(frames.first), expected = await _rgba(stock);
      return (same: listEquals(actual, expected), width: stock.width, height: stock.height, hash: sha256.convert(actual).toString());
    } finally { stock.dispose(); codec.dispose(); }
  }))!;
  expect((frames.first.width, frames.first.height), (result.width, result.height));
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
    directory = await Directory.systemTemp.createTemp('aw-drawer-art-copy-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    final fonts = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      fonts.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await fonts.load();
    await TestFonts.loadFamily('MaterialIcons', [TestFonts.materialFont('MaterialIcons-Regular.otf')]);
    for (var i = 0; i < _healthy.length; i++) { art[_healthy[i]] = _photo(60 + i); }
    art[_bad] = Uint8List.fromList([1, 2, 3, 4]);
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

  for (final (platform, full, tv) in const [
    (TargetPlatform.android, false, true),
    (TargetPlatform.iOS, false, false),
    (TargetPlatform.windows, false, false),
    (TargetPlatform.android, true, false),
  ]) {
    testWidgets('Actual player drawer thumbnail encoded-copy parity ($platform full=$full tv=$tv)', (t) async {
      final tag = '${platform.name}-full=$full-tv=$tv';
      final manager = cache.DefaultCacheManager();
      expect(CachedNetworkImageProvider.defaultCacheManager, same(manager));
      final gates = <String, Completer<void>>{names[_shared]!: Completer<void>(), names[_bad]!: Completer<void>()};
      final oldFiles = manager.store.fileSystem;
      final work = _DrawerReads(oldFiles, gates);
      manager.store.fileSystem = work;
      final oldQuality = highQualityArtwork.value;
      highQualityArtwork.value = true;
      final imageCache = PaintingBinding.instance.imageCache;
      imageCache..clear()..clearLiveImages();
      t.view.physicalSize = const Size(1680, 1000);
      t.view.devicePixelRatio = 2;
      final dpr = full ? 19.0 : 2.0;
      int? budget() => artworkDisplayDecodeWidth(paintedWidth: 104, devicePixelRatio: dpr, highQuality: highQualityArtwork.value, sizeHighQualityToDisplay: true);
      bool native() => !_stock && platform != TargetPlatform.windows && budget() != null;
      final titles = ['البداية', 'الجسر', 'المدينة', 'الاختبار', 'بلا صورة', 'الغروب', 'السفر', 'النهاية'];
      const posters = [_shared, _shared, _third, _bad, null, _far1, _far2, _far3];
      final episodes = [for (var i = 0; i < titles.length; i++) Episode(name: titles[i], url: 'https://drawer-title.fixture.invalid/episode-${i + 1}', season: 1, episode: i + 1, posterUrl: posters[i])];
      final show = MultimediaItem(title: 'رحلة', url: 'https://drawer-title.fixture.invalid/series', posterUrl: '', contentType: MultimediaContentType.anime, episodes: episodes);
      final watched = _Watched();
      final container = ProviderContainer(overrides: [
        playerControllerProvider.overrideWith(() => _Player(show, episodes.first)),
        detailsControllerProvider(detailsControllerKey(show)).overrideWith(_Details.new),
        downloadsProvider.overrideWith(_Downloads.new),
        downloadedFilesProvider.overrideWith(_Files.new),
        historyRepositoryProvider.overrideWithValue(_History()),
        episodeWatchRepositoryProvider.overrideWithValue(watched),
      ]);
      final visible = ValueNotifier(false);
      final chosen = <Episode>[];
      ImageStream? badStream;
      ImageStreamListener? badListener;
      var badErrors = 0, badImages = 0;
      int count(String url) => url == _shared ? 2 : 1;
      String routeWitness() => [..._healthy, _bad].map((url) {
        final file = names[url]!;
        return '${url.split('/').last}:mounted=${_leaf(url).evaluate().length},'
            'visible=${_leaf(url, skipOffstage: true).evaluate().length},'
            'decoded=${_raw(url).evaluate().length},'
            'visibleDecoded=${_raw(url, skipOffstage: true).evaluate().length},'
            'opens=${work.opened.where((name) => name == file).length},'
            'reads=${work.reads[file] ?? 0}';
      }).join(' ');
      void expectCopies(String url, int copies) {
        final name = names[url]!;
        expect(work.opened, contains(name));
        expect(work.reads[name] ?? 0, copies, reason: '$tag $url encoded copies');
        expect(work.bytes[name] ?? 0, copies * art[url]!.length);
      }
      Future<String> verify(String phase, String url) async {
        final hash = await _verify(t, url, art[url]!, budget(), native(), count(url));
        final name = names[url]!;
        final frame = t.widget<RawImage>(_raw(url).first).image!;
        debugPrintSynchronously('DRAWER_ART_COPY $tag $phase $url decoded=${frame.width}x${frame.height} reads=${work.reads[name] ?? 0} bytes=${work.bytes[name] ?? 0} rgba=$hash');
        return hash;
      }
      Future<void> frame(String phase) async => debugPrintSynchronously('DRAWER_ART_FRAME $tag $phase ${await _paint(t)}');
      try {
        await t.pumpWidget(UncontrolledProviderScope(container: container, child: MaterialApp(
          locale: const Locale('ar'), theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
          localizationsDelegates: AppLocalizations.localizationsDelegates, supportedLocales: AppLocalizations.supportedLocales,
          builder: full ? (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(devicePixelRatio: dpr), child: child!) : null,
          home: Scaffold(body: RepaintBoundary(key: _root, child: Stack(fit: StackFit.expand, children: [
            const ColoredBox(color: Color(0xff213552)),
            ValueListenableBuilder<bool>(valueListenable: visible, builder: (_, open, _) => PlayerSidePanel(
              isVisible: open, isTv: tv, onDismiss: () => visible.value = false,
              child: PlayerEpisodesPanel(item: show, isVisible: open, isTv: tv, onClose: () => visible.value = false,
                onChooseStartupEpisode: (episode) async { chosen.add(episode); }),
            )),
          ]))),
        )));
        await t.pumpAndSettle();
        expect(find.byType(PlayerEpisodesPanel), findsNothing);
        expect(work.opened, isEmpty);
        visible.value = true;
        await t.pump();
        await t.pumpAndSettle();
        await _wait(t, () => work.opened.contains(names[_shared]!) && work.opened.contains(names[_bad]!) && _leaf(_shared).evaluate().length == 2 && _leaf(_bad).evaluate().length == 1, '$tag held streams', diagnostics: routeWitness);
        for (final url in [..._healthy, _bad]) {
          expect(_leaf(url), findsNWidgets(count(url)), reason: routeWitness());
        }
        expect(_leaf(_shared, skipOffstage: true), findsNWidgets(2));
        expect(_leaf(_third, skipOffstage: true), findsOneWidget);
        expect(_leaf(_bad, skipOffstage: true), findsOneWidget);
        expect(_leaf(_far3, skipOffstage: true), findsNothing);
        expect(find.text(titles.first).hitTestable(), findsOneWidget);
        expect(budget() == null, full);
        for (final leaf in t.widgetList<OctoImage>(_leaf(_shared))) { _assertLeaf(leaf, _shared, budget(), native()); }
        _assertLeaf(t.widget<OctoImage>(_leaf(_bad)), _bad, budget(), native());
        expect(_raw(_shared), findsNothing);
        expect(_raw(_bad), findsNothing);
        expect(work.reads[names[_shared]] ?? 0, 0);
        expect(work.reads[names[_bad]] ?? 0, 0);
        await _wait(t, () => _healthy.where((url) => url != _shared).every((url) => _raw(url).evaluate().length == 1), '$tag other cold frames', diagnostics: routeWitness);
        expect(_raw(_third, skipOffstage: true), findsOneWidget);
        expect(_raw(_far3, skipOffstage: true), findsNothing);
        expect(_raw(_far3), findsOneWidget);
        await t.pump();
        await frame('held');

        final badLeaf = t.widget<OctoImage>(_leaf(_bad));
        final config = createLocalImageConfiguration(t.element(_leaf(_bad)));
        final observed = badLeaf.image.resolve(config);
        final listener = ImageStreamListener((info, _) { badImages++; info.dispose(); }, onError: (Object error, StackTrace? _) { badErrors++; });
        badStream = observed;
        badListener = listener;
        observed.addListener(listener);
        expect(badLeaf.image.resolve(config).completer, same(observed.completer));
        gates[names[_shared]]!.complete();
        gates[names[_bad]]!.complete();
        await _wait(t, () => badErrors > 0 && _raw(_shared).evaluate().length == 2, '$tag decode/error');
        expect(badErrors, 1);
        expect(badImages, 0);
        observed.removeListener(listener);
        badStream = null;
        badListener = null;
        await t.pumpAndSettle();
        expect(_raw(_bad), findsNothing);
        expect(find.descendant(of: _leaf(_bad), matching: find.byIcon(Icons.movie_outlined)), findsOneWidget);
        expectCopies(_bad, native() ? 0 : 1);
        final firstHashes = <String, String>{};
        for (final url in _healthy) {
          firstHashes[url] = await verify('cold', url);
          expectCopies(url, native() ? 0 : 1);
        }
        expect(find.byWidgetPredicate((w) => w is LinearProgressIndicator && w.value == .25), findsOneWidget);
        await frame('cold');

        watched.firstWatched = true;
        container.read(episodeWatchRevisionProvider.notifier).bump();
        await t.pumpAndSettle();
        expect(find.byWidgetPredicate((w) => w is LinearProgressIndicator && w.value == .25), findsNothing);
        expect(find.byWidgetPredicate((w) => w is LinearProgressIndicator && w.value == 1), findsOneWidget);
        expect(await verify('watch-change', _shared), firstHashes[_shared]);
        expectCopies(_shared, native() ? 0 : 1);
        await frame('watch-change');

        await t.drag(find.byType(ListView), const Offset(0, -600));
        await t.pumpAndSettle();
        final ending = find.text(titles.last);
        expect(ending.hitTestable(), findsOneWidget);
        expect(_raw(_far3, skipOffstage: true), findsOneWidget);
        expect(_raw(_shared, skipOffstage: true), findsNothing);
        debugPrintSynchronously('DRAWER_ART_READY $tag scroll-end ${routeWitness()}');
        expect(await verify('scroll-end', _far3), firstHashes[_far3]);
        expectCopies(_far3, native() ? 0 : 1);
        await frame('scroll-end');
        await t.tap(ending);
        await t.pumpAndSettle();
        expect(chosen, [episodes.last]);
        expect(visible.value, isFalse);
        expect(_leaf(_shared, skipOffstage: true), findsNothing);
        expect(find.byType(PlayerEpisodesPanel), findsNothing);
        expect(_leaf(_shared), findsNWidgets(2));
        visible.value = true;
        await t.pumpAndSettle();
        expect(find.text(titles.first).hitTestable(), findsOneWidget);
        expect(_raw(_shared, skipOffstage: true), findsNWidgets(2));
        expect(_raw(_far3, skipOffstage: true), findsNothing);
        expect(await verify('reopen', _shared), firstHashes[_shared]);
        for (final url in _healthy) { expectCopies(url, native() ? 0 : 1); }
        await frame('reopen');

        if (!full) {
          highQualityArtwork.value = false;
          await t.pump();
          for (final url in _healthy) {
            await verify('standard', url);
            expectCopies(url, native() ? 0 : 2);
          }
          await t.pumpAndSettle();
          debugPrintSynchronously('DRAWER_ART_READY $tag standard ${routeWitness()}');
          await frame('standard');
        }
      } finally {
        for (final gate in gates.values) { if (!gate.isCompleted) gate.complete(); }
        if (badStream != null && badListener != null) badStream!.removeListener(badListener!);
        await t.pumpWidget(const SizedBox.shrink());
        await t.pump();
        container.dispose();
        visible.dispose();
        manager.store.fileSystem = oldFiles;
        highQualityArtwork.value = oldQuality;
        imageCache..clear()..clearLiveImages();
        t.view.reset();
      }
    }, variant: TargetPlatformVariant.only(platform));
  }
}
