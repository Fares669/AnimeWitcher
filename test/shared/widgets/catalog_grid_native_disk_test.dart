import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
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
import '../../support/test_fonts.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/core/network/poster_decode_queue.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:animewitcher/shared/widgets/thumbnail_error_placeholder.dart';

const _stock=bool.fromEnvironment('STOCK_CATALOG_GRID_DISK');
const _root=ValueKey('catalog-grid-art-frame');
const _grid=ValueKey('catalog-grid-art-grid');
const _origin='https://catalog-grid-disk.fixture.invalid';
String _url(int i)=>'$_origin/$i.jpg';
const _unresolved='$_origin/unresolved.jpg',_bad='$_origin/bad.jpg',_replacement='$_origin/replacement.jpg';
const _sourceW=640,_sourceH=960;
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
Future<void> _wait(WidgetTester t, bool Function() ready, String stage, [String Function()? witness]) async {
  var polls = 0;
  for (; polls < 250 && !ready(); polls++) { await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8))); await t.pump(); }
  debugPrintSynchronously('GRID_ART_READY $stage ready=${ready()} polls=$polls ${witness?.call() ?? ''}');
  expect(ready(), isTrue, reason: stage);
}
Future<void> _settleArtwork(WidgetTester t) async { await t.pump(const Duration(milliseconds: 160)); await t.pump(); }
class _Art implements ArtworkFallbackService {
  final result=Completer<String?>();final calls=<int>[];
  @override String? cachedAnimeResolution(int id,{required bool preferBanner})=>id==7001?_url(10):id==8000?null:'';
  @override String? cachedTitleResolution(String title)=>title=='تالف'?null:'';
  @override ({String? cover,String? banner})? cachedManga(int? malId,String title)=>(cover:null,banner:null);
  @override Future<String?> posterFor(int id){calls.add(id);return result.future;}
  @override dynamic noSuchMethod(Invocation invocation)=>throw StateError('Unexpected artwork request ${invocation.memberName}');
}
MultimediaItem _item(int i,{bool bad=false}) => MultimediaItem(
  url:'https://catalog-grid-title.fixture.invalid/$i',provider:'fixture',title:bad?'تالف':'عمل $i',
  posterUrl:bad?_bad:i==1?_url(0):i==10?_unresolved:_url(i),
  contentType:i==4?MultimediaContentType.manga:MultimediaContentType.anime,year:2024,
  syncData:bad?{'malId':'8000'}:i==10?{'malId':'7001'}:null,
);
Finder _card(int i,{bool skipOffstage=false})=>find.byKey(ValueKey('grid-art-$i'),skipOffstage:skipOffstage);
Finder _owner(int i)=>find.descendant(of:_card(i),matching:find.byType(FallbackPosterImage,skipOffstage:false),skipOffstage:false);
Finder _leaf(int i)=>find.descendant(of:_owner(i),matching:find.byType(OctoImage,skipOffstage:false),skipOffstage:false);
Finder _raw(int i)=>find.descendant(of:_leaf(i),matching:find.byWidgetPredicate((w)=>w is RawImage&&w.image!=null,skipOffstage:false),skipOffstage:false);
Finder _plate(int i)=>find.descendant(of:_card(i),matching:find.byType(PosterPlate,skipOffstage:false),skipOffstage:false);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;late PathProviderPlatform originalPaths;
  final art=<String,Uint8List>{},names=<String,String>{};
  final healthy=[for(var i=0;i<12;i++) if(i!=1) _url(i),_replacement];
  setUpAll(() async {
    directory=await Directory.systemTemp.createTemp('aw-catalog-grid-disk-');originalPaths=PathProviderPlatform.instance;PathProviderPlatform.instance=_Paths(directory.path);
    final fonts=FontLoader(AppTheme.appFontFamily);for(final weight in ['Regular','Medium','SemiBold','Bold']) {fonts.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));}await fonts.load();await TestFonts.loadFamily('MaterialIcons',[TestFonts.materialFont('MaterialIcons-Regular.otf')]);
    for(var i=0;i<healthy.length;i++) {art[healthy[i]]=_photo(250+i);}art[_bad]=Uint8List.fromList([1,2,3,4]);
    for(final entry in art.entries){await posterCacheManager.putFile(entry.key,entry.value,fileExtension:'jpg',maxAge:const Duration(hours:1));names[entry.key]=(await posterCacheManager.getFileFromCache(entry.key))!.file.path.split(Platform.pathSeparator).last;}
  });
  tearDownAll(() async {try{await posterCacheManager.dispose();await directory.delete(recursive:true);}finally{PathProviderPlatform.instance=originalPaths;}});
  for(final (platform,lowRam,wide,full) in const [
    (TargetPlatform.android,false,false,false),(TargetPlatform.iOS,false,false,false),(TargetPlatform.android,true,false,false),(TargetPlatform.android,false,true,false),
    (TargetPlatform.linux,false,true,false),(TargetPlatform.macOS,false,true,false),(TargetPlatform.windows,false,true,false),(TargetPlatform.android,false,false,true),
  ]) {
    testWidgets('Actual catalog grid preserves native cache/queue/artwork ($platform lowRam=$lowRam wide=$wide full=$full)',(t) async {
      final tag='${platform.name}-low=$lowRam-wide=$wide-full=$full';
      final desktop=platform==TargetPlatform.windows||platform==TargetPlatform.macOS||platform==TargetPlatform.linux;
      final errorCase=!wide&&!lowRam&&!full&&(platform==TargetPlatform.android||platform==TargetPlatform.iOS);
      final oldFiles=posterCacheManager.store.fileSystem;
      final firstGate=Completer<void>(),badGate=Completer<void>();
      final work=_DrawerReads(oldFiles,{names[_url(0)]!:firstGate,names[_bad]!:badGate});posterCacheManager.store.fileSystem=work;
      final oldQuality=highQualityArtwork.value,oldFallback=artworkFallbackEnabled.value,oldHost=malArtworkUnreachable.value,oldLowRam=artworkUsesLowRamAndroid;
      final oldSize=imageCache.maximumSize,oldBytes=imageCache.maximumSizeBytes;
      highQualityArtwork.value=full;artworkFallbackEnabled.value=true;malArtworkUnreachable.value=false;configureArtworkMemoryClass(lowRamAndroid:lowRam);imageCache..clear()..clearLiveImages();
      expect(PosterDecodeQueue.shared.concurrency,lowRam?2:4);expect(PosterDecodeQueue.shared.activeCount,0);expect(PosterDecodeQueue.shared.queuedCount,0);
      final logical=wide?const Size(1000,620):const Size(430,690);
      t.view.physicalSize=logical*2;t.view.devicePixelRatio=2;final dpr=full?16.0:2.0;
      final scroll=ScrollController();
      final items=ValueNotifier<List<MultimediaItem>>([for(var i=0;i<12;i++) _item(i)]);
      final service=_Art();final opened=<int>[];
      final expectedReads=<String,int>{};final signatures=<(String,int?),String>{};
      ImageStream? badStream;ImageStreamListener? badListener;var errors=0,invalidFrames=0;
      bool queueFor(int? budget)=>lowRam||(desktop&&!highQualityArtwork.value&&budget!=null);
      bool quietFor(int? budget)=>!_stock&&budget!=null&&!queueFor(budget);
      bool nativeFor(int? budget)=>platform!=TargetPlatform.windows&&(queueFor(budget)||quietFor(budget));
      int? budgetFor(int i)=>artworkDisplayDecodeWidth(paintedWidth:MultimediaCardLayout.cardWidth(t.element(_card(i)),isPortrait:true),devicePixelRatio:dpr,highQuality:highQualityArtwork.value,sizeHighQualityToDisplay:true);
      String expectedUrl(int i)=>i==10?_url(10):items.value[i].posterUrl;
      List<int> mounted({bool visible=false})=>[for(var i=0;i<12;i++) if(_card(i,skipOffstage:visible).evaluate().isNotEmpty) i];
      String witness()=> 'mounted=${mounted()} visible=${mounted(visible:true)} '+art.keys.map((url)=>'${url.split('/').last}:reads=${work.reads[names[url]]??0},opens=${work.opened.where((n)=>n==names[url]).length}').join(' ');
      void assertPolicy(int i,String url,int? budget){
        final owner=t.widget<FallbackPosterImage>(_owner(i)),leaf=t.widget<OctoImage>(_leaf(i)),source=_source(leaf)!;
        final ordinary=CachedNetworkImageProvider(url,cacheManager:posterCacheManager);
        expect(owner.imageUrl,items.value[i].posterUrl);expect(owner.malId,items.value[i].artworkLookupMalId);expect(owner.manga,items.value[i].contentType==MultimediaContentType.manga);
        expect(owner.memCacheWidth,budget);expect(owner.queueStaticPosterDecode,queueFor(budget));expect(owner.quietNativeDisk,quietFor(budget));
        expect(source,ordinary);expect(ordinary,source);expect(source.hashCode,ordinary.hashCode);expect(source.cacheManager,same(posterCacheManager));expect(source.headers,isNull);expect(source.cacheKey,isNull);
        expect(source is QueuedPosterImageProvider,queueFor(budget)||(quietFor(budget)&&platform!=TargetPlatform.windows));
        if(source is QueuedPosterImageProvider) expect(source.reportProgress,budget==null);
        if(budget==null){expect(leaf.image,isNot(isA<ResizeImage>()));}else{final resize=leaf.image as ResizeImage;expect(resize.width,budget);expect(resize.height,isNull);expect(resize.allowUpscaling,isFalse);}
        expect(leaf.fit,BoxFit.cover);expect(leaf.alignment,Alignment.center);expect(leaf.filterQuality,FilterQuality.medium);expect(leaf.width,double.infinity);expect(leaf.height,double.infinity);
        expect(leaf.fadeInDuration,const Duration(milliseconds:120));expect(leaf.fadeOutDuration,Duration.zero);expect(leaf.gaplessPlayback,isTrue);expect(leaf.progressIndicatorBuilder,isNull);expect(leaf.placeholderBuilder,isNotNull);expect(leaf.errorBuilder,isNotNull);
      }
      void expectReads(String url,int count){final name=names[url]!;expect(work.reads[name]??0,count,reason:'$tag $url exact encoded reads');expect(work.bytes[name]??0,count*art[url]!.length);}
      Future<String> verify(int i,String url,String phase) async {
        final budget=budgetFor(i);expect(budget==null,full);
        final width=budget==null||budget>_sourceW?_sourceW:budget;
        await _wait(t,()=>_raw(i).evaluate().length==1&&(t.widget<RawImage>(_raw(i)).image?.width==width),'$tag $phase tile$i width=$width',witness);
        assertPolicy(i,url,budget);
        final leaf=t.widget<OctoImage>(_leaf(i));final raw=t.widget<RawImage>(_raw(i)).image!;
        final key=await ResizeImage.resizeIfNeeded(budget,null,CachedNetworkImageProvider(url,cacheManager:posterCacheManager)).obtainKey(ImageConfiguration.empty);
        final actual=await leaf.image.obtainKey(ImageConfiguration.empty);expect(actual,key);expect(actual.hashCode,key.hashCode);expect(imageCache.statusForKey(key).keepAlive,isTrue);
        final size=t.getSize(_raw(i)),cardSize=t.getSize(_card(i));expect(size.width,cardSize.width);expect(size.height,greaterThan(0));expect(size.height,lessThan(cardSize.height));
        final pair=(url,budget);final previous=signatures[pair];
        final result=(await t.runAsync(() async {
          final pixels=await _rgba(raw);final hash=sha256.convert(pixels).toString();
          if(previous!=null) return(hash:hash,same:hash==previous,width:raw.width,height:raw.height);
          final codec=await ui.instantiateImageCodec(art[url]!,targetWidth:budget,allowUpscaling:false);final expected=(await codec.getNextFrame()).image;
          try{return(hash:hash,same:listEquals(pixels,await _rgba(expected)),width:expected.width,height:expected.height);}finally{expected.dispose();codec.dispose();}
        }))!;
        expect(result.same,isTrue,reason:'exact decoded RGBA or same already verified key');expect((raw.width,raw.height),(result.width,result.height));
        if(previous==null){signatures[pair]=result.hash;expectedReads.update(url,(v)=>v+(nativeFor(budget)?0:1),ifAbsent:()=>nativeFor(budget)?0:1);debugPrintSynchronously('GRID_ART_COPY $tag $phase $url budget=$budget decoded=${raw.width}x${raw.height} size=${size.width}x${size.height} reads=${work.reads[names[url]]??0} bytes=${work.bytes[names[url]]??0} rgba=${result.hash}');}
        expect(work.opened,contains(names[url]!));expectReads(url,expectedReads[url]!);return result.hash;
      }
      Future<void> paint(String phase) async=>debugPrintSynchronously('GRID_ART_FRAME $tag $phase ${await _paint(t)}');
      Future<Set<int>> scan(String phase) async {
        final indices=mounted(),visible=mounted(visible:true);
        expect(indices,isNotEmpty);expect(visible,isNotEmpty);expect(indices,containsAll(visible));
        debugPrintSynchronously('GRID_ART_MOUNT $tag $phase mounted=$indices visible=$visible');
        for(final i in indices){await verify(i,expectedUrl(i),phase);}
        if(indices.contains(0)&&indices.contains(1)) {expect(t.widget<RawImage>(_raw(0)).image!.isCloneOf(t.widget<RawImage>(_raw(1)).image!),isTrue);}
        await _wait(t,()=>PosterDecodeQueue.shared.activeCount==0&&PosterDecodeQueue.shared.queuedCount==0,'$tag $phase decode queue drained');
        await _settleArtwork(t);await paint(phase);return indices.toSet();
      }
      Future<void> toEnd() async {
        final target=_card(11,skipOffstage:true),scrollable=find.descendant(of:find.byKey(_grid),matching:find.byType(Scrollable));expect(scrollable,findsOneWidget);
        await t.scrollUntilVisible(target,180,scrollable:scrollable,maxScrolls:12);await t.ensureVisible(target);await t.pumpAndSettle();expect(target.hitTestable(),findsOneWidget);expect(scroll.position.pixels,greaterThan(0));
      }
      Future<void> phase(String label) async {
        expect(scroll.position.pixels,0);expect(_card(0,skipOffstage:true).hitTestable(),findsOneWidget);expect(_card(11,skipOffstage:true).hitTestable(),findsNothing);
        if(!wide){expect(mounted().toSet().difference(mounted(visible:true).toSet()),isNotEmpty,reason:'actual sliver-cached offstage poster');}
        final seen=await scan('$label-top');await toEnd();seen.addAll(await scan('$label-end'));expect(seen,equals({for(var i=0;i<12;i++) i}));
        for(var i=0;i<12;i++){expectReads(i==1?_url(0):_url(i),expectedReads[i==1?_url(0):_url(i)]!);}
      }
      try {
        await t.pumpWidget(ProviderScope(overrides:[artworkFallbackServiceProvider.overrideWithValue(service)],child:MaterialApp(locale:const Locale('ar'),theme:AppTheme.createPaletteTheme(AppTheme.oceanPalette),localizationsDelegates:AppLocalizations.localizationsDelegates,supportedLocales:AppLocalizations.supportedLocales,debugShowCheckedModeBanner:false,
          builder:full?(context,child)=>MediaQuery(data:MediaQuery.of(context).copyWith(devicePixelRatio:dpr),child:child!):null,
          home:Scaffold(body:RepaintBoundary(key:_root,child:ValueListenableBuilder<List<MultimediaItem>>(valueListenable:items,builder:(context,values,_){final padding=MultimediaCardLayout.catalogGridHorizontalPadding(context);return GridView.builder(key:_grid,controller:scroll,padding:EdgeInsets.symmetric(horizontal:padding),gridDelegate:MultimediaCardLayout.portraitCatalogGridDelegate(context,horizontalPadding:padding),itemCount:values.length,itemBuilder:(_,i)=>MultimediaCard.fromItem(key:ValueKey('grid-art-$i'),item:values[i],heroTag:'grid-hero-$i',selection:i==0?true:null,onTap:()=>opened.add(i)));}))),
        )));
        await _wait(t,()=>work.opened.contains(names[_url(0)]!)&&_leaf(0).evaluate().length==1&&_leaf(1).evaluate().length==1,'$tag held shared posters',witness);
        assertPolicy(0,_url(0),budgetFor(0));assertPolicy(1,_url(0),budgetFor(1));expect(_raw(0),findsNothing);expect(_raw(1),findsNothing);expect(_plate(0),findsOneWidget);expect(_plate(1),findsOneWidget);expectReads(_url(0),0);
        for(final i in mounted().where((i)=>i!=0&&i!=1)){await verify(i,expectedUrl(i),'held-other');}
        await _settleArtwork(t);await paint('held');firstGate.complete();
        await phase(full?'full':'standard');
        if(!full){scroll.jumpTo(0);await t.pumpAndSettle();await t.tap(_card(0,skipOffstage:true).hitTestable());await t.pumpAndSettle();expect(opened,[0]);highQualityArtwork.value=true;await t.pump();await phase('quality');}
        expect(service.calls,isEmpty);expect(work.opened,isNotEmpty);
        if(errorCase){
          items.value=[...items.value.take(11),_item(11,bad:true)];await t.pump();
          await _wait(t,()=>work.opened.contains(names[_bad]!)&&_leaf(11).evaluate().length==1,'$tag changed visible tile held',witness);
          expect(_card(11,skipOffstage:true).hitTestable(),findsOneWidget);assertPolicy(11,_bad,budgetFor(11));expect(_raw(11),findsNothing);expect(_plate(11),findsOneWidget);expectReads(_bad,0);await paint('changed-held');
          final leaf=t.widget<OctoImage>(_leaf(11));final configuration=createLocalImageConfiguration(t.element(_leaf(11)));final stream=leaf.image.resolve(configuration);
          final listener=ImageStreamListener((info,_) {invalidFrames++;info.dispose();},onError:(Object e,StackTrace? _){errors++;});badStream=stream;badListener=listener;stream.addListener(listener);expect(leaf.image.resolve(configuration).completer,same(stream.completer));
          badGate.complete();await _wait(t,()=>errors>0&&service.calls.length==1,'$tag malformed bitmap fallback',witness);expect(errors,1);expect(invalidFrames,0);expect(service.calls,[8000]);stream.removeListener(listener);badStream=null;badListener=null;expect(_raw(11),findsNothing);expect(find.descendant(of:_card(11),matching:find.byType(ThumbnailErrorPlaceholder)),findsOneWidget);
          expectedReads[_bad]=nativeFor(budgetFor(11))?0:1;expectReads(_bad,expectedReads[_bad]!);await _settleArtwork(t);await paint('changed-error');
          service.result.complete(_replacement);await verify(11,_replacement,'changed-fallback');await _settleArtwork(t);await paint('changed-fallback');
        }
        for(final url in art.keys){expectReads(url,expectedReads[url]??0);}
        expect(PosterDecodeQueue.shared.concurrency,lowRam?2:4);await _wait(t,()=>PosterDecodeQueue.shared.activeCount==0&&PosterDecodeQueue.shared.queuedCount==0,'$tag final queue drained');
        await t.pumpWidget(const SizedBox.shrink());await t.pump(const Duration(seconds:2));for(final url in art.keys){expectReads(url,expectedReads[url]??0);}expect(t.takeException(),isNull);
      } finally {
        if(!firstGate.isCompleted) firstGate.complete();if(!badGate.isCompleted) badGate.complete();if(!service.result.isCompleted) service.result.complete(null);if(badStream!=null&&badListener!=null) badStream!.removeListener(badListener!);
        await t.pumpWidget(const SizedBox.shrink());await t.pump();items.dispose();scroll.dispose();posterCacheManager.store.fileSystem=oldFiles;highQualityArtwork.value=oldQuality;artworkFallbackEnabled.value=oldFallback;malArtworkUnreachable.value=oldHost;configureArtworkMemoryClass(lowRamAndroid:oldLowRam);imageCache..clear()..clearLiveImages()..maximumSize=oldSize..maximumSizeBytes=oldBytes;t.view.reset();
      }
    },variant:TargetPlatformVariant.only(platform),timeout:const Timeout(Duration(seconds:120)));
  }
}
