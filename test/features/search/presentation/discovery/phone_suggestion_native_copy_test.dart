import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/presentation/widgets/phone_suggestion_box.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:animewitcher/shared/widgets/poster_plate.dart';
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

const _stock = bool.fromEnvironment('STOCK_SUGGESTION_DISK_COPY');
const _root = ValueKey('phone-suggestion-art-frame');
const _origin = 'https://phone-suggestion-art.fixture.invalid';
const _shared = '$_origin/shared.jpg', _third = '$_origin/third.jpg', _bad = '$_origin/bad.jpg';
const _alternate = '$_origin/alternate.jpg', _manga = '$_origin/manga.jpg', _replacement = '$_origin/replacement.jpg';
const _healthy = [_shared, _third, _alternate, _manga, _replacement];
const _sourceW = 720, _sourceH = 1080, _budget = 108;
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
Future<Uint8List> _rgba(ui.Image image) async => Uint8List.sublistView((await image.toByteData(format: ui.ImageByteFormat.rawRgba))!);
Future<String> _paint(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_root));
  return (await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try { return sha256.convert(await _rgba(image)).toString(); }
    finally { image.dispose(); }
  }))!;
}
class _Artwork extends Fake implements ArtworkFallbackService {
  final bad = Completer<String?>();
  final ids = <int>[];
  final titles = <String>[];
  @override String? cachedAnimeResolution(int id, {required bool preferBanner}) => null;
  @override String? cachedTitleResolution(String title) => null;
  @override Future<String?> posterFor(int id) { ids.add(id); return bad.future; }
  @override Future<String?> posterForTitle(String title) async { titles.add(title); return null; }
}
MultimediaItem _item(String key, String title, String photo, {int? malId, MultimediaContentType kind = MultimediaContentType.anime}) => MultimediaItem(title: title, url: 'https://suggestion-title.fixture.invalid/$key', posterUrl: photo, contentType: kind, year: 2025, syncData: malId == null ? null : {'malId': '$malId'});
Finder _row(MultimediaItem item) => find.byKey(ValueKey('phone-suggestion-${item.url}'));
Finder _leaf(String url) => find.byWidgetPredicate((w) => w is OctoImage && _source(w)?.url == url, skipOffstage: false);
Finder _raw(String url) => find.descendant(of: _leaf(url), matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null, skipOffstage: false), skipOffstage: false);
Finder _plate(MultimediaItem item) => find.descendant(of: _row(item), matching: find.byType(PosterPlate));
Future<void> _wait(WidgetTester t, bool Function() ready, String stage, [String Function()? witness]) async {
  var polls = 0;
  for (; polls < 250 && !ready(); polls++) { await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8))); await t.pump(); }
  debugPrintSynchronously('SUGGESTION_ART_READY $stage ready=${ready()} polls=$polls ${witness?.call() ?? ''}');
  expect(ready(), isTrue, reason: stage);
}
Future<void> _settleArtwork(WidgetTester t) async { await t.pump(const Duration(milliseconds: 160)); await t.pump(); }
void _assertLeaf(OctoImage leaf, String url, bool native) {
  final provider = _source(leaf)!;
  final stock = CachedNetworkImageProvider(url, cacheManager: posterCacheManager);
  expect(provider, stock); expect(stock, provider); expect(provider.hashCode, stock.hashCode);
  expect(provider.cacheManager, same(posterCacheManager)); expect(provider.cacheKey, isNull); expect(provider.headers, isNull);
  expect(provider is QueuedPosterImageProvider, native);
  if (provider is QueuedPosterImageProvider) expect(provider.reportProgress, isFalse);
  expect((leaf.image as ResizeImage).width, _budget);
  expect(leaf.fit, BoxFit.cover); expect(leaf.alignment, Alignment.center); expect(leaf.filterQuality, FilterQuality.medium);
  expect(leaf.fadeInDuration, const Duration(milliseconds: 120)); expect(leaf.fadeOutDuration, Duration.zero); expect(leaf.gaplessPlayback, isTrue);
  expect(leaf.progressIndicatorBuilder, isNull); expect(leaf.placeholderBuilder, isNotNull); expect(leaf.errorBuilder, isNotNull);
}
Future<String> _verify(WidgetTester t, String url, Uint8List encoded, bool native, int copies) async {
  await _wait(t, () => _raw(url).evaluate().length == copies && _raw(url).evaluate().every((e) => (e.widget as RawImage).image!.width == _budget), 'decode $url copies=$copies');
  expect(_leaf(url), findsNWidgets(copies));
  final originalKey = await ResizeImage.resizeIfNeeded(_budget, null, CachedNetworkImageProvider(url, cacheManager: posterCacheManager)).obtainKey(ImageConfiguration.empty);
  for (final leaf in t.widgetList<OctoImage>(_leaf(url))) { _assertLeaf(leaf, url, native); final key = await leaf.image.obtainKey(ImageConfiguration.empty); expect(key, originalKey); expect(key.hashCode, originalKey.hashCode); }
  expect(imageCache.statusForKey(originalKey).keepAlive, isTrue);
  final frames = t.widgetList<RawImage>(_raw(url)).map((w) => w.image!).toList();
  for (var i = 0; i < copies; i++) { expect(t.getSize(_raw(url).at(i)), const Size(36, 52)); expect(frames[i].isCloneOf(frames.first), isTrue); }
  final result = (await t.runAsync(() async {
    final codec = await ui.instantiateImageCodec(encoded, targetWidth: _budget, allowUpscaling: false);
    final expected = (await codec.getNextFrame()).image;
    try { final raw = await _rgba(frames.first); return (same: listEquals(raw, await _rgba(expected)), width: expected.width, height: expected.height, hash: sha256.convert(raw).toString()); }
    finally { expected.dispose(); codec.dispose(); }
  }))!;
  expect((frames.first.width, frames.first.height), (result.width, result.height)); expect(result.same, isTrue, reason: 'exact decoded RGBA');
  return result.hash;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform originalPaths;
  final art = <String, Uint8List>{};
  final names = <String, String>{};
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('aw-phone-suggestion-art-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    final fonts = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) { fonts.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf')); }
    await fonts.load();
    await TestFonts.loadFamily('MaterialIcons', [TestFonts.materialFont('MaterialIcons-Regular.otf')]);
    for (var i = 0; i < _healthy.length; i++) { art[_healthy[i]] = _photo(140 + i); }
    art[_bad] = Uint8List.fromList([1, 2, 3, 4]);
    for (final entry in art.entries) {
      await posterCacheManager.putFile(entry.key, entry.value, fileExtension: 'jpg', maxAge: const Duration(hours: 1));
      names[entry.key] = (await posterCacheManager.getFileFromCache(entry.key))!.file.path.split(Platform.pathSeparator).last;
    }
  });
  tearDownAll(() async {
    try { await posterCacheManager.dispose(); await directory.delete(recursive: true); }
    finally { PathProviderPlatform.instance = originalPaths; }
  });
  for (final platform in const [TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.windows]) {
    testWidgets('Actual phone suggestions cached artwork parity ($platform)', (t) async {
      final tag = platform.name;
      final native = !_stock && platform != TargetPlatform.windows;
      final copies = native ? 0 : 1;
      final oldFiles = posterCacheManager.store.fileSystem;
      final gates = {for (final url in [_shared, _bad, _replacement]) names[url]!: Completer<void>()};
      final work = _DrawerReads(oldFiles, gates);
      posterCacheManager.store.fileSystem = work;
      final oldFallback = artworkFallbackEnabled.value, oldReachability = malArtworkUnreachable.value;
      artworkFallbackEnabled.value = true;
      malArtworkUnreachable.value = false;
      imageCache..clear()..clearLiveImages();
      t.view.physicalSize = const Size(780,1400);
      t.view.devicePixelRatio = 2;
      final service = _Artwork();
      final first = _item('1','البداية',_shared), second = _item('2','الجسر',_shared), bad = _item('3','الاختبار',_bad,malId: 42);
      final third = _item('4','المدينة',_third), manga = _item('5','رحلة الغد',_manga,kind:MultimediaContentType.manga), missing = _item('6','بلا صورة','',kind:MultimediaContentType.manga);
      final initial = [first,second,bad,third,manga,missing];
      final replacement = _item('1','البداية',_replacement);
      final state = ValueNotifier<({String query, List<MultimediaItem> items})>((query:'رحلة',items:initial));
      final focus = FocusNode();
      final opened = <MultimediaItem>[], submitted = <String>[];
      ImageStream? badStream;
      ImageStreamListener? badListener;
      var errors = 0, invalidFrames = 0;
      void expectReads(String url) {
        final name = names[url]!;
        expect(work.opened, contains(name)); expect(work.reads[name] ?? 0, copies, reason: '$tag $url'); expect(work.bytes[name] ?? 0, copies * art[url]!.length);
      }
      String witness() => [..._healthy,_bad].map((url) => '${url.split('/').last}:mounted=${_leaf(url).evaluate().length},decoded=${_raw(url).evaluate().length},opens=${work.opened.where((name) => name == names[url]).length},reads=${work.reads[names[url]] ?? 0}').join(' ');
      Future<String> verify(String phase,String url,int count) async {
        final hash = await _verify(t,url,art[url]!,native,count);
        final frame = t.widget<RawImage>(_raw(url).first).image!;
        debugPrintSynchronously('SUGGESTION_ART_COPY $tag $phase $url decoded=${frame.width}x${frame.height} reads=${work.reads[names[url]] ?? 0} bytes=${work.bytes[names[url]] ?? 0} rgba=$hash');
        expectReads(url); return hash;
      }
      Future<void> paint(String phase) async => debugPrintSynchronously('SUGGESTION_ART_FRAME $tag $phase ${await _paint(t)}');
      try {
        await t.pumpWidget(ProviderScope(overrides:[artworkFallbackServiceProvider.overrideWithValue(service)],child:MaterialApp(
          locale:const Locale('ar'),theme:AppTheme.createPaletteTheme(AppTheme.oceanPalette),localizationsDelegates:AppLocalizations.localizationsDelegates,supportedLocales:AppLocalizations.supportedLocales,
          home:Scaffold(body:RepaintBoundary(key:_root,child:Padding(padding:const EdgeInsets.fromLTRB(12,12,12,4),child:Align(alignment:Alignment.topCenter,child:ValueListenableBuilder(valueListenable:state,builder:(_, snapshot, _) => PhoneSuggestionBox(query:snapshot.query,items:snapshot.items.take(3).toList(),animation:[snapshot.items[3]],manga:snapshot.items.skip(4).toList(),loading:false,firstItemFocusNode:focus,onOpen:opened.add,onSeeAll:()=>submitted.add(snapshot.query))))))),
        )));
        await _wait(t,()=>work.opened.contains(names[_shared]!) && work.opened.contains(names[_bad]!) && _raw(_third).evaluate().length==1 && _raw(_manga).evaluate().length==1 && service.titles.length==1,'$tag held original files',witness);
        expect(service.ids,isEmpty); expect(service.titles,[missing.title]);
        for(final item in initial) {expect(_row(item).hitTestable(),findsOneWidget); final owner=t.widget<FallbackPosterImage>(find.descendant(of:_row(item),matching:find.byType(FallbackPosterImage))); expect(owner.imageUrl,item.posterUrl);expect(owner.title,item.artworkLookupTitle);expect(owner.malId,item.artworkLookupMalId);expect(owner.memCacheWidth,_budget);expect(owner.quietNativeDisk,!_stock);}
        expect(_leaf(_shared),findsNWidgets(2));expect(_leaf(_bad),findsOneWidget);
        for(final leaf in t.widgetList<OctoImage>(_leaf(_shared))) {_assertLeaf(leaf,_shared,native);}
        _assertLeaf(t.widget<OctoImage>(_leaf(_bad)),_bad,native);
        expect(_raw(_shared),findsNothing);expect(_raw(_bad),findsNothing);
        expect(work.reads[names[_shared]]??0,0);expect(work.reads[names[_bad]]??0,0);
        await _settleArtwork(t);
        for(final item in [first,second,bad,missing]) {expect(_plate(item),findsOneWidget);}
        await paint('held');
        final leaf=t.widget<OctoImage>(_leaf(_bad));
        final configuration=createLocalImageConfiguration(t.element(_leaf(_bad)));
        final stream=leaf.image.resolve(configuration);
        final listener=ImageStreamListener((info,_) {invalidFrames++;info.dispose();},onError:(Object e,StackTrace? _) {errors++;});
        badStream=stream;badListener=listener;stream.addListener(listener);
        expect(leaf.image.resolve(configuration).completer,same(stream.completer));
        gates[names[_shared]]!.complete();gates[names[_bad]]!.complete();
        await _wait(t,()=>_raw(_shared).evaluate().length==2 && errors>0 && service.ids.length==1,'$tag corrupt file reaches fallback lookup',witness);
        expect(errors,1);expect(invalidFrames,0);expect(service.ids,[42]);
        stream.removeListener(listener);badStream=null;badListener=null;
        expect(_raw(_bad),findsNothing);expect(_plate(bad),findsOneWidget);expectReads(_bad);
        await _settleArtwork(t);await paint('error');
        service.bad.complete(_alternate);
        await _wait(t,()=>_raw(_alternate).evaluate().length==1,'$tag real fallback frame',witness);
        await _settleArtwork(t);
        final hashes=<String,String>{};
        for(final url in [_shared,_third,_manga,_alternate]) {hashes[url]=await verify('initial',url,url==_shared?2:1);}
        expect(_leaf(_bad),findsNothing);expect(_plate(missing),findsOneWidget);expect(service.ids,[42]);expect(service.titles,[missing.title]);
        focus.requestFocus();await t.pumpAndSettle();expect(focus.hasPrimaryFocus,isTrue);await paint('initial');
        state.value=(query:'رحلة جديدة',items:[replacement,...initial.skip(1)]);
        await t.pump();
        await _wait(t,()=>work.opened.contains(names[_replacement]!), '$tag replaced result held',witness);
        expect(_leaf(_shared),findsOneWidget);expect(_raw(_replacement),findsNothing);expect(_plate(replacement),findsOneWidget);expect(focus.hasPrimaryFocus,isTrue);expect(work.reads[names[_replacement]]??0,0);await paint('replacement-held');
        gates[names[_replacement]]!.complete();
        await _wait(t,()=>_raw(_replacement).evaluate().length==1,'$tag replaced result decode',witness);
        await _settleArtwork(t);await verify('replacement',_replacement,1);
        expect(await verify('shared-survivor',_shared,1),hashes[_shared]);await paint('replacement');
        state.value=(query:'رحلة',items:initial);
        await t.pumpAndSettle();
        expect(_leaf(_replacement),findsNothing);expect(await verify('cached-back',_shared,2),hashes[_shared]);expect(focus.hasPrimaryFocus,isTrue);await paint('cached-back');
        // A real shorter keyboard gap: all image backing metrics cover
        // mounted results, while actual navigation requires hit testing.
        t.view.viewInsets=FakeViewPadding(bottom:900);
        await t.pumpAndSettle();
        final footer=find.byKey(const ValueKey('phone-suggestion-see-all'));
        expect(footer.hitTestable(),findsOneWidget);final pinned=t.getRect(footer);
        expect(_row(missing).hitTestable(),findsNothing);
        await t.ensureVisible(_row(manga));await t.pumpAndSettle();
        expect(_row(manga).hitTestable(),findsOneWidget);expect(t.getRect(footer),pinned);
        expect(await verify('keyboard-scroll',_manga,1),hashes[_manga]);await paint('keyboard-scroll');
        await t.tap(_row(manga).hitTestable());await t.pumpAndSettle();expect(opened,[manga]);
        await t.tap(footer.hitTestable());await t.pumpAndSettle();expect(submitted,['رحلة']);
        expect(service.ids,[42]);expect(service.titles,[missing.title]);for(final url in [..._healthy,_bad]) {expectReads(url);}
        expect(t.takeException(),isNull);
      } finally {
        for(final gate in gates.values) {if(!gate.isCompleted) gate.complete();}
        if(!service.bad.isCompleted) service.bad.complete(null);
        if(badStream!=null && badListener!=null) badStream!.removeListener(badListener!);
        await t.pumpWidget(const SizedBox.shrink());await t.pump();state.dispose();focus.dispose();posterCacheManager.store.fileSystem=oldFiles;artworkFallbackEnabled.value=oldFallback;malArtworkUnreachable.value=oldReachability;imageCache..clear()..clearLiveImages();t.view.reset();
      }
    },variant:TargetPlatformVariant.only(platform));
  }
}
