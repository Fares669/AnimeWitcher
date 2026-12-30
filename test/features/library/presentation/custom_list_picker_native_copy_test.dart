import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/library/presentation/widgets/custom_list_add_picker.dart';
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
import '../../../support/test_fonts.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart' show animeWitcherNativeProviderId;
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:dio/dio.dart' show CancelToken;

const _stock = bool.fromEnvironment('STOCK_LIST_PICKER_DISK_COPY');
const _root = ValueKey('list-picker-art-frame');
const _origin = 'https://list-picker-art.fixture.invalid';
const _shared = '$_origin/shared.jpg', _third = '$_origin/third.jpg', _bad = '$_origin/bad.jpg';
const _more = '$_origin/more.jpg', _replacement = '$_origin/replacement.jpg';
const _healthy = [_shared, _third, _more, _replacement];
const _sourceW = 720, _sourceH = 1080, _budget = 120;
const _launch = ValueKey('list-picker-art-launch');
const _query = ValueKey('custom-list-title-query');
MultimediaItem _item(String id, String title, String poster) => MultimediaItem(url:'https://picker-catalog.fixture.invalid/$id',title:title,posterUrl:poster,provider:animeWitcherNativeProviderId,contentType:MultimediaContentType.anime,year:2025);
ProviderMediaPage _page(List<MultimediaItem> items,{int? next}) => ProviderMediaPage(items:items,nextOffset:next??0,hasMore:next!=null);
Finder _row(MultimediaItem item,{bool skipOffstage=false}) => find.byKey(ValueKey((false,item.url)),skipOffstage:skipOffstage);
Finder _rowArt(MultimediaItem item) => find.descendant(of:_row(item),matching:find.byType(FallbackPosterImage,skipOffstage:false),skipOffstage:false);
Finder _plate(MultimediaItem item) => find.descendant(of:_row(item),matching:find.byType(PosterPlate,skipOffstage:false),skipOffstage:false);
Finder _action(MultimediaItem item,String label) => find.descendant(of:_row(item),matching:find.widgetWithText(FilledButton,label));
Future<void> _type(WidgetTester t,String text) async {
  await t.enterText(find.byKey(_query),text);
  await t.testTextInput.receiveAction(TextInputAction.search);
  await t.pump();await t.pump();
}
Future<void> _reveal(WidgetTester t, Finder target,{double delta=100}) async {
  final scroll = find.descendant(of:find.byType(Dialog),matching:find.byWidgetPredicate((w)=>w is Scrollable && w.axisDirection==AxisDirection.down));
  expect(scroll,findsOneWidget);
  await t.scrollUntilVisible(target,delta,scrollable:scroll,maxScrolls:8);
  await t.ensureVisible(target);await t.pumpAndSettle();expect(target.hitTestable(),findsOneWidget);
}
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
Finder _leaf(String url) => find.byWidgetPredicate((w) => w is OctoImage && _source(w)?.url == url, skipOffstage: false);
Finder _raw(String url) => find.descendant(of: _leaf(url), matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null, skipOffstage: false), skipOffstage: false);
Future<void> _wait(WidgetTester t, bool Function() ready, String stage, [String Function()? witness]) async {
  var polls = 0;
  for (; polls < 250 && !ready(); polls++) { await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8))); await t.pump(); }
  debugPrintSynchronously('PICKER_ART_READY $stage ready=${ready()} polls=$polls ${witness?.call() ?? ''}');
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
  for (var i = 0; i < copies; i++) { expect(t.getSize(_raw(url).at(i)), const Size(40, 56)); expect(frames[i].isCloneOf(frames.first), isTrue); }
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
    directory = await Directory.systemTemp.createTemp('aw-list-picker-art-');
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
  for (final platform in const [TargetPlatform.android,TargetPlatform.iOS,TargetPlatform.windows]) {
    testWidgets('Actual custom list picker cached artwork parity ($platform)',(t) async {
      final tag=platform.name;
      final native=!_stock && platform!=TargetPlatform.windows;
      final copies=native?0:1;
      final oldFiles=posterCacheManager.store.fileSystem;
      final gates={for(final url in [_shared,_replacement,_bad]) names[url]!:Completer<void>()};
      final work=_DrawerReads(oldFiles,gates);
      posterCacheManager.store.fileSystem=work;
      final oldFallback=artworkFallbackEnabled.value, oldReachability=malArtworkUnreachable.value;
      artworkFallbackEnabled.value=false;malArtworkUnreachable.value=false;
      imageCache..clear()..clearLiveImages();
      t.view.physicalSize=const Size(856,1560);t.view.devicePixelRatio=2;
      final first=_item('1','البداية',_shared),second=_item('2','الجسر',_shared),third=_item('3','المدينة',_third),missing=_item('4','بلا صورة','');
      final extra=_item('5','الربيع',_more),changed=_item('3','مدينة جديدة',_replacement),bad=_item('6','الاختبار',_bad);
      final owner=ValueNotifier(true);
      final calls=<({String query,CustomListSearchKind kind,int offset,int limit})>[];
      final writes=<MultimediaItem>[];
      final writeGate=Completer<bool>();
      ImageStream? badStream;ImageStreamListener? badListener;
      var errors=0,invalidFrames=0;
      Future<ProviderMediaPage> search(String query,{required CustomListSearchKind kind,required int offset,required int limit,required CancelToken cancelToken}) async {
        calls.add((query:query,kind:kind,offset:offset,limit:limit));
        expect(cancelToken.isCancelled,isFalse);
        if(query=='رحلة' && offset==0) return _page([first,first,second,third,missing],next:30);
        if(query=='رحلة' && offset==30) return _page([first,extra]);
        if(query=='جديد' && offset==0) return _page([first,changed,bad]);
        throw StateError('Unexpected query $query/$offset');
      }
      void expectReads(String url) {
        final name=names[url]!;expect(work.opened,contains(name));expect(work.reads[name]??0,copies,reason:'$tag $url');expect(work.bytes[name]??0,copies*art[url]!.length);
      }
      String witness() => [..._healthy,_bad].map((url)=>'${url.split('/').last}:mounted=${_leaf(url).evaluate().length},decoded=${_raw(url).evaluate().length},opens=${work.opened.where((name)=>name==names[url]).length},reads=${work.reads[names[url]]??0}').join(' ');
      Future<String> verify(String phase,String url,int count) async {
        final hash=await _verify(t,url,art[url]!,native,count);
        final frame=t.widget<RawImage>(_raw(url).first).image!;
        debugPrintSynchronously('PICKER_ART_COPY $tag $phase $url decoded=${frame.width}x${frame.height} reads=${work.reads[names[url]]??0} bytes=${work.bytes[names[url]]??0} rgba=$hash');
        expectReads(url);return hash;
      }
      Future<void> paint(String phase) async=>debugPrintSynchronously('PICKER_ART_FRAME $tag $phase ${await _paint(t)}');
      void verifyOwner(MultimediaItem item) {
        final art=t.widget<FallbackPosterImage>(_rowArt(item));
        expect(art.imageUrl,item.posterUrl);expect(art.memCacheWidth,_budget);expect(art.quietNativeDisk,!_stock);
        expect(art.malId,isNull);expect(art.title,isNull);expect(art.queueStaticPosterDecode,isFalse);expect(art.reuseDecodedCache,isFalse);
      }
      try {
        await t.pumpWidget(ProviderScope(child:MaterialApp(
          locale:const Locale('ar'),localizationsDelegates:AppLocalizations.localizationsDelegates,supportedLocales:AppLocalizations.supportedLocales,theme:AppTheme.createPaletteTheme(AppTheme.oceanPalette),debugShowCheckedModeBanner:false,
          builder:(_,child)=>RepaintBoundary(key:_root,child:child),
          home:Scaffold(body:Builder(builder:(context)=>FilledButton(key:_launch,onPressed:()=>unawaited(showCustomListAddPicker(context,listTitle:'أنمي نهاية الأسبوع',containsTitle:(_)=>false,onAdd:(item){writes.add(item);return writeGate.future;},ownerActive:owner,search:search)),child:const Text('إضافة عمل')))),
        )));
        await t.tap(find.byKey(_launch));await t.pumpAndSettle();
        expect(find.text('إضافة إلى القائمة'),findsOneWidget);expect(work.opened,isEmpty);
        await _type(t,'  رحلة  ');
        await _wait(t,()=>work.opened.contains(names[_shared]!) && _raw(_third).evaluate().length==1,'$tag initial held rows',witness);
        expect(calls.single,(query:'رحلة',kind:CustomListSearchKind.anime,offset:0,limit:30));
        for(final item in [first,second,third,missing]) {expect(_row(item),findsOneWidget);expect(_row(item,skipOffstage:true).hitTestable(),findsOneWidget);}
        for(final item in [first,second,third]) {verifyOwner(item);}
        expect(_rowArt(missing),findsNothing);expect(_plate(missing),findsOneWidget);
        expect(_leaf(_shared),findsNWidgets(2));expect(_raw(_shared),findsNothing);expect(work.reads[names[_shared]]??0,0);
        for(final leaf in t.widgetList<OctoImage>(_leaf(_shared))) {_assertLeaf(leaf,_shared,native);}
        await _settleArtwork(t);expect(_plate(first),findsOneWidget);expect(_plate(second),findsOneWidget);await paint('held');
        gates[names[_shared]]!.complete();
        await _wait(t,()=>_raw(_shared).evaluate().length==2,'$tag shared backing',witness);
        await _settleArtwork(t);
        final firstHash=await verify('initial-shared',_shared,2);
        await verify('initial-third',_third,1);await paint('initial');
        final add=_action(first,'إضافة');expect(add.hitTestable(),findsOneWidget);
        await t.tap(add);await t.tap(add);await t.pump();expect(writes,[first]);expect(find.text('جارٍ الإضافة…'),findsOneWidget);
        expect(await verify('pending-add',_shared,2),firstHash);
        writeGate.complete(true);await t.pumpAndSettle();
        expect(find.descendant(of:_row(first),matching:find.text('مضاف')),findsOneWidget);
        expect(await verify('added',_shared,2),firstHash);await paint('added');
        final next=find.text('نتائج إضافية');await _reveal(t,next);await t.tap(next.hitTestable());await t.pumpAndSettle();
        expect(calls.map((c)=>c.offset),[0,30]);
        await _reveal(t,_row(extra,skipOffstage:true));
        await _wait(t,()=>_raw(_more).evaluate().length==1,'$tag appended page decode',witness);await _settleArtwork(t);
        verifyOwner(extra);await verify('page-more',_more,1);expect(find.text('نتائج إضافية'),findsNothing);await paint('more');
        await _reveal(t,find.byKey(_query),delta:-100);
        expect(_row(first),findsOneWidget);expect(find.descendant(of:_row(first),matching:find.text('مضاف')),findsOneWidget);
        expect(await verify('page-back',_shared,2),firstHash);await paint('page-back');
        await _type(t,'جديد');
        await _wait(t,()=>work.opened.contains(names[_replacement]!) && work.opened.contains(names[_bad]!) && _raw(_shared).evaluate().length==1,'$tag new query held assets',witness);
        expect(calls.map((c)=>(c.query,c.offset)),[('رحلة',0),('رحلة',30),('جديد',0)]);
        expect(calls.every((c)=>c.kind==CustomListSearchKind.anime && c.limit==30),isTrue);
        expect(_row(second),findsNothing);expect(_row(extra),findsNothing);expect(_leaf(_third),findsNothing);
        expect(_row(changed,skipOffstage:true).hitTestable(),findsOneWidget);expect(_row(bad,skipOffstage:true).hitTestable(),findsOneWidget);
        verifyOwner(changed);verifyOwner(bad);
        expect(_raw(_replacement),findsNothing);expect(_raw(_bad),findsNothing);expect(_plate(changed),findsOneWidget);expect(_plate(bad),findsOneWidget);
        expect(work.reads[names[_replacement]]??0,0);expect(work.reads[names[_bad]]??0,0);
        expect(await verify('new-query-warm',_shared,1),firstHash);await paint('new-query-held');
        gates[names[_replacement]]!.complete();await _wait(t,()=>_raw(_replacement).evaluate().length==1,'$tag replacement frame',witness);await _settleArtwork(t);
        await verify('new-query-replacement',_replacement,1);await paint('new-query');
        final leaf=t.widget<OctoImage>(_leaf(_bad));_assertLeaf(leaf,_bad,native);
        final configuration=createLocalImageConfiguration(t.element(_leaf(_bad)));
        final stream=leaf.image.resolve(configuration);
        final listener=ImageStreamListener((info,_) {invalidFrames++;info.dispose();},onError:(Object e,StackTrace? _) {errors++;});
        badStream=stream;badListener=listener;stream.addListener(listener);expect(leaf.image.resolve(configuration).completer,same(stream.completer));
        gates[names[_bad]]!.complete();await _wait(t,()=>errors>0 && _plate(bad).evaluate().length==1,'$tag corrupt current poster',witness);
        expect(errors,1);expect(invalidFrames,0);stream.removeListener(listener);badStream=null;badListener=null;
        await _settleArtwork(t);expect(_raw(_bad),findsNothing);expect(_plate(bad),findsOneWidget);expectReads(_bad);await paint('error');
        // Retire the actual modal before its normal 1.2s retry window. The
        // public decoded cache still belongs to existing artwork policy.
        owner.value=false;await t.pumpAndSettle();
        expect(find.text('لم تعد هذه القائمة متاحة'),findsOneWidget);expect(find.byKey(_query),findsNothing);
        for(final url in [..._healthy,_bad]) {expect(_leaf(url),findsNothing);expectReads(url);}
        final publicKey=await ResizeImage.resizeIfNeeded(_budget,null,CachedNetworkImageProvider(_shared,cacheManager:posterCacheManager)).obtainKey(ImageConfiguration.empty);
        expect(imageCache.statusForKey(publicKey).keepAlive,isTrue);
        await paint('retired');await t.tap(find.text('إغلاق').hitTestable());await t.pumpAndSettle();
        expect(find.byType(Dialog),findsNothing);expect(find.byKey(_launch),findsOneWidget);expect(writes,[first]);expect(calls.length,3);expect(t.takeException(),isNull);
      } finally {
        for(final gate in gates.values) {if(!gate.isCompleted) gate.complete();}
        if(!writeGate.isCompleted) writeGate.complete(false);
        if(badStream!=null && badListener!=null) badStream!.removeListener(badListener!);
        await t.pumpWidget(const SizedBox.shrink());await t.pump();owner.dispose();posterCacheManager.store.fileSystem=oldFiles;artworkFallbackEnabled.value=oldFallback;malArtworkUnreachable.value=oldReachability;imageCache..clear()..clearLiveImages();t.view.reset();
      }
    },variant:TargetPlatformVariant.only(platform));
  }
}
