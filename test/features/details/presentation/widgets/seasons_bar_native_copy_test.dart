import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_seasons_bar.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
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
import 'package:animewitcher/core/account/animewitcher_comment_models.dart' show animeWitcherNativeProviderId;
import 'package:dio/dio.dart' show CancelToken;
import 'package:animewitcher/core/extensions/item_provider_resolution.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/services/anilist_franchise_service.dart';
import 'package:animewitcher/core/services/anizip_service.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/anilist_synopsis.dart';
import '../../../../support/memory_storage_service.dart';

const _stock=bool.fromEnvironment('STOCK_SEASONS_DISK_COPY');
const _stockFallback=bool.fromEnvironment('STOCK_SEASON_FALLBACK_COPY');
const _root=ValueKey('season-art-frame');
const _origin='https://season-art.fixture.invalid';
const _page='$_origin/page.jpg', _shared='$_origin/shared.jpg', _bad='$_origin/bad.jpg', _far='$_origin/far.jpg';
const _alternate='$_origin/alternate.jpg', _coldPage='$_origin/cold-page.jpg';
const _healthy=[_page,_shared,_far,_alternate,_coldPage];
const _sourceW=960,_sourceH=540,_budget=400;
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
Uint8List _photo(int seed, {int width = _sourceW, int height = _sourceH}) {
  final rgba = Uint8List(width * height * 4);
  var value = seed;
  for (var i = 0; i < rgba.length; i += 4) {
    value = (value * 1664525 + 1013904223) & 0xffffffff;
    rgba[i] = value >> 24;
    rgba[i + 1] = value >> 16;
    rgba[i + 2] = value >> 8;
    rgba[i + 3] = 255;
  }
  return img.encodeJpg(img.Image.fromBytes(width: width, height: height, bytes: rgba.buffer, order: img.ChannelOrder.rgba), quality: 93);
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
  debugPrintSynchronously('SEASON_ART_READY $stage ready=${ready()} polls=$polls ${witness?.call() ?? ''}');
  expect(ready(), isTrue, reason: stage);
}
Future<void> _settleArtwork(WidgetTester t) async { await t.pump(const Duration(milliseconds: 160)); await t.pump(); }
MultimediaItem _show(int id,{bool local=false,String? relation,String poster='',String? banner})=>MultimediaItem(title:'رحلة الربيع $id',url:local?'catalog/$id':'anilist-mal:$id',posterUrl:poster,bannerUrl:banner,year:2020+id,catalogType:'مسلسل',contentType:MultimediaContentType.anime,provider:local?animeWitcherNativeProviderId:null,relationType:relation,syncData:{'malId':'$id','anilistFormat':'TV','anilistId':'$id'});
class _Graph implements AniListFranchiseService {
  final calls=<int>[];
  @override Future<String?> fetchEnglishSynopsis(AniListSynopsisLookup lookup,{required CancelToken cancelToken}) async=>null;
  @override Future<AniListFranchiseNode?> fetchByMalId(int malId) async {calls.add(malId);return AniListFranchiseNode(item:_show(malId),related:malId==1?[for(var id=2;id<=6;id++) _show(id,relation:'SEQUEL')]:const[]);}
}
class _Catalog implements AnimeWitcherNativeProvider {
  _Catalog(this.items);final Map<int,MultimediaItem> items;final calls=<List<int>>[];
  @override Future<Map<int,MultimediaItem>> resolveCatalogAnimeByMalIds(Iterable<int> rawIds) async {final ids=rawIds.toList();calls.add(ids);return {for(final id in ids) if(items[id]!=null) id:items[id]!};}
  @override dynamic noSuchMethod(Invocation i)=>super.noSuchMethod(i);
}
class _Labels implements AniZipService {
  final calls=<int>[];
  @override Future<AniZipMapping?> fetchSeasonMapping(int id) async {calls.add(id);return null;}
  @override dynamic noSuchMethod(Invocation i)=>super.noSuchMethod(i);
}
class _Art implements ArtworkFallbackService {
  String? currentOverride;final calls=<int>[];
  @override String? cachedAnimeResolution(int id,{required bool preferBanner})=>id==1?currentOverride:id==6?'':null;
  @override String? cachedTitleResolution(String title)=>null;
  @override Future<String?> bannerFor(int id) async {calls.add(id);return null;}
  @override dynamic noSuchMethod(Invocation i)=>super.noSuchMethod(i);
}
Finder _owner(int id)=>find.descendant(of:find.byTooltip('رحلة الربيع $id',skipOffstage:false),matching:find.byType(FallbackPosterImage,skipOffstage:false),skipOffstage:false);
Finder _leaf(String url,{required bool primary})=>find.byWidgetPredicate((w)=>w is OctoImage && _source(w)?.url==url && (primary?identical(_source(w)?.cacheManager,posterCacheManager):_source(w)?.cacheManager==null),skipOffstage:false);
Finder _raw(String url,{required bool primary})=>find.byElementPredicate((element){
  final widget=element.widget;
  if(widget is! RawImage || widget.image==null) return false;
  CachedNetworkImageProvider? nearest;
  element.visitAncestorElements((ancestor){final w=ancestor.widget;if(w is OctoImage){nearest=_source(w);return false;}return true;});
  final source=nearest;
  return source!=null && source.url==url && (primary?identical(source.cacheManager,posterCacheManager):source.cacheManager==null);
},skipOffstage:false);
void _assertLeaf(OctoImage leaf,String url,{required bool primary,required bool native}) {
  final provider=_source(leaf)!;
  final stock=CachedNetworkImageProvider(url,cacheManager:primary?posterCacheManager:null);
  expect(provider,stock);expect(stock,provider);expect(provider.hashCode,stock.hashCode);
  expect(provider.cacheManager,primary?same(posterCacheManager):isNull);expect(provider.cacheKey,isNull);expect(provider.headers,isNull);expect(provider is QueuedPosterImageProvider,native);
  expect(provider.maxWidth,isNull);expect(provider.maxHeight,isNull);
  if(provider is QueuedPosterImageProvider) expect(provider.reportProgress,!primary);
  expect((leaf.image as ResizeImage).width,_budget);expect(leaf.fit,BoxFit.cover);
  expect(leaf.filterQuality,primary?FilterQuality.medium:FilterQuality.low);
  expect(leaf.fadeInDuration,Duration(milliseconds:primary?120:500));expect(leaf.fadeOutDuration,Duration(milliseconds:primary?0:1000));expect(leaf.gaplessPlayback,primary);
  expect(leaf.fadeInCurve,Curves.easeIn);expect(leaf.fadeOutCurve,Curves.easeOut);
  expect(leaf.progressIndicatorBuilder,isNull);expect(leaf.placeholderBuilder,isNotNull);expect(leaf.errorBuilder,isNotNull);
  if(!primary) expect(leaf.alignment,Alignment.center);
}
Future<String> _verify(WidgetTester t,String url,Uint8List encoded,{required bool primary,required bool native,required int copies}) async {
  final raw=_raw(url,primary:primary),leaves=_leaf(url,primary:primary);
  await _wait(t,()=>raw.evaluate().length==copies && raw.evaluate().every((e)=>(e.widget as RawImage).image!.width==_budget),'decode $url primary=$primary copies=$copies');
  expect(leaves,findsNWidgets(copies));
  final originalKey=await ResizeImage.resizeIfNeeded(_budget,null,CachedNetworkImageProvider(url,cacheManager:primary?posterCacheManager:null)).obtainKey(ImageConfiguration.empty);
  for(final leaf in t.widgetList<OctoImage>(leaves)) {_assertLeaf(leaf,url,primary:primary,native:native);final key=await leaf.image.obtainKey(ImageConfiguration.empty);expect(key,originalKey);expect(key.hashCode,originalKey.hashCode);}
  expect(imageCache.statusForKey(originalKey).keepAlive,isTrue);
  final frames=t.widgetList<RawImage>(raw).map((w)=>w.image!).toList();
  for(var i=0;i<copies;i++) {expect(t.getSize(raw.at(i)),const Size(186,92));expect(frames[i].isCloneOf(frames.first),isTrue);}
  final result=(await t.runAsync(() async {final codec=await ui.instantiateImageCodec(encoded,targetWidth:_budget,allowUpscaling:false);final expected=(await codec.getNextFrame()).image;try{final rgba=await _rgba(frames.first);return(same:listEquals(rgba,await _rgba(expected)),width:expected.width,height:expected.height,hash:sha256.convert(rgba).toString());}finally{expected.dispose();codec.dispose();}}))!;
  expect((frames.first.width,frames.first.height),(result.width,result.height));expect(result.same,isTrue,reason:'exact decoded RGBA');return result.hash;
}
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;late PathProviderPlatform originalPaths;late cache.CacheManager defaultCache;
  final art=<String,Uint8List>{},posterNames=<String,String>{},defaultNames=<String,String>{};
  setUpAll(() async {
    directory=await Directory.systemTemp.createTemp('aw-season-native-copy-');originalPaths=PathProviderPlatform.instance;PathProviderPlatform.instance=_Paths(directory.path);
    final fonts=FontLoader(AppTheme.appFontFamily);for(final weight in ['Regular','Medium','SemiBold','Bold']) {fonts.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));}await fonts.load();await TestFonts.loadFamily('MaterialIcons',[TestFonts.materialFont('MaterialIcons-Regular.otf')]);
    for(var i=0;i<_healthy.length;i++) {final url=_healthy[i];art[url]=url==_shared?_photo(201+i,width:720,height:1080):_photo(201+i);}
    art[_bad]=Uint8List.fromList([1,2,3,4]);
    defaultCache=cache.DefaultCacheManager();expect(CachedNetworkImageProvider.defaultCacheManager,same(defaultCache));
    for(final entry in art.entries) {await posterCacheManager.putFile(entry.key,entry.value,fileExtension:'jpg',maxAge:const Duration(hours:1));posterNames[entry.key]=(await posterCacheManager.getFileFromCache(entry.key))!.file.path.split(Platform.pathSeparator).last;}
    for(final url in [_page,_coldPage]) {await defaultCache.putFile(url,art[url]!,fileExtension:'jpg',maxAge:const Duration(hours:1));defaultNames[url]=(await defaultCache.getFileFromCache(url))!.file.path.split(Platform.pathSeparator).last;}
  });
  tearDownAll(() async {try{await posterCacheManager.dispose();}finally{try{await defaultCache.dispose();await directory.delete(recursive:true);}finally{PathProviderPlatform.instance=originalPaths;}}});
  for(final platform in const [TargetPlatform.android,TargetPlatform.iOS,TargetPlatform.windows]) {
    testWidgets('Actual season cards retain decode/cache/scroll/fallback parity ($platform)',(t) async {
      final tag=platform.name;final native=!_stock&&platform!=TargetPlatform.windows;
      final nativeFallback=native&&!_stockFallback;
      final posterCopies=native?0:1;
      final oldPosterFiles=posterCacheManager.store.fileSystem,oldDefaultFiles=defaultCache.store.fileSystem;
      final badGate=Completer<void>(),coldGate=Completer<void>();
      final work=_DrawerReads(oldPosterFiles,{posterNames[_bad]!:badGate});
      final defaultWork=_DrawerReads(oldDefaultFiles,{defaultNames[_coldPage]!:coldGate});
      posterCacheManager.store.fileSystem=work;defaultCache.store.fileSystem=defaultWork;
      final oldFallback=artworkFallbackEnabled.value,oldReachability=malArtworkUnreachable.value;
      artworkFallbackEnabled.value=true;malArtworkUnreachable.value=false;imageCache..clear()..clearLiveImages();
      t.view.physicalSize=const Size(1400,900);t.view.devicePixelRatio=2;
      final graph=_Graph(),labels=_Labels(),service=_Art();
      final catalog=_Catalog({2:_show(2,local:true,poster:_shared),3:_show(3,local:true,banner:_shared),4:_show(4,local:true,banner:_bad),5:_show(5,local:true,banner:_far),6:_show(6,local:true)});
      final current=ValueNotifier<(int,MultimediaItem)>((0,_show(1,local:true,banner:_page)));final opened=<MultimediaItem>[];
      final store=MemoryStorageService()..settings[SeasonsBarStyleNotifier.storageKey]=SeasonsBarStyle.cards.name;
      final container=ProviderContainer(overrides:[itemSourceProvider(animeWitcherNativeProviderId).overrideWithValue(catalog),storageServiceProvider.overrideWithValue(store),aniListFranchiseServiceProvider.overrideWithValue(graph),seasonsBarAniZipProvider.overrideWithValue(labels),artworkFallbackServiceProvider.overrideWithValue(service)]);
      ui.Image? pageBacking;ImageStream? badStream;ImageStreamListener? badListener;var errors=0,invalidFrames=0;
      void expectPoster(String url){final name=posterNames[url]!;expect(work.opened,contains(name));expect(work.reads[name]??0,posterCopies,reason:'$tag poster $url');expect(work.bytes[name]??0,posterCopies*art[url]!.length);}
      int defaultOpens(String url)=>defaultWork.opened.where((name)=>name==defaultNames[url]).length;
      void expectDefault(String url,int decodes){
        final name=defaultNames[url]!;
        // Opening cache metadata/file and copying its encoded bytes are
        // distinct: a cold native decode must still access the same file.
        expect(defaultOpens(url)>0,decodes>0);
        final copies=nativeFallback?0:decodes;
        expect(defaultWork.reads[name]??0,copies,reason:'$tag default $url');
        expect(defaultWork.bytes[name]??0,copies*art[url]!.length);
      }
      String witness()=>[..._healthy,_bad].map((url)=>'${url.split('/').last}:primary=${_leaf(url,primary:true).evaluate().length},default=${_leaf(url,primary:false).evaluate().length},decodedPrimary=${_raw(url,primary:true).evaluate().length},decodedDefault=${_raw(url,primary:false).evaluate().length},posterReads=${work.reads[posterNames[url]]??0},defaultReads=${defaultWork.reads[defaultNames[url]]??0}').join(' ');
      Future<String> verify(String phase,String url,{bool primary=true,int count=1,int defaultDecodes=0}) async {
        final hash=await _verify(t,url,art[url]!,primary:primary,native:primary?native:nativeFallback,copies:count);
        final frame=t.widget<RawImage>(_raw(url,primary:primary).first).image!;
        final reads=primary?work:defaultWork,name=primary?posterNames[url]!:defaultNames[url]!;
        debugPrintSynchronously('SEASON_ART_COPY $tag $phase $url cache=${primary?'poster':'default'} decoded=${frame.width}x${frame.height} reads=${reads.reads[name]??0} bytes=${reads.bytes[name]??0} rgba=$hash');
        if(primary) {expectPoster(url);}else{
          expectDefault(url,defaultDecodes);
          debugPrintSynchronously('C42_SEASON_FALLBACK $tag $phase $url cards=$count opens=${defaultOpens(url)} reads=${reads.reads[name]??0} bytes=${reads.bytes[name]??0} rgba=$hash');
        }return hash;
      }
      Future<void> paint(String phase) async=>debugPrintSynchronously('SEASON_ART_FRAME $tag $phase ${await _paint(t)}');
      void verifyMetadata(){expect(graph.calls,[1,2,3,4,5,6]);expect(catalog.calls,[[2,3,4,5,6]]);expect(labels.calls,[1,2,3,4,5,6]);}
      void verifyOwner(int id,String url,Alignment alignment,{String? displaying}) {
        final owner=t.widget<FallbackPosterImage>(_owner(id));expect(owner.imageUrl,url);expect(owner.malId,id);expect(owner.preferBanner,isTrue);expect(owner.memCacheWidth,_budget);expect(owner.quietNativeDisk,!_stock);expect(owner.alignment,alignment);expect(owner.queueStaticPosterDecode,isFalse);expect(owner.reuseDecodedCache,isFalse);
        if(displaying!=null){final leaf=t.widget<OctoImage>(find.descendant(of:_owner(id),matching:_leaf(displaying,primary:true),skipOffstage:false));expect(leaf.alignment,alignment);_assertLeaf(leaf,displaying,primary:true,native:native);}
      }
      Future<void> move(String label,int season) async {final arrow=find.byTooltip(label);expect(arrow.hitTestable(),findsOneWidget);await t.tap(arrow.hitTestable());await t.pumpAndSettle();expect(find.text('الموسم $season').hitTestable(),findsOneWidget);}
      try {
        await t.pumpWidget(UncontrolledProviderScope(container:container,child:MaterialApp(locale:const Locale('ar'),theme:AppTheme.createPaletteTheme(AppTheme.oceanPalette),localizationsDelegates:AppLocalizations.localizationsDelegates,supportedLocales:AppLocalizations.supportedLocales,debugShowCheckedModeBanner:false,
          home:Scaffold(body:SafeArea(child:RepaintBoundary(key:_root,child:ValueListenableBuilder(valueListenable:current,builder:(_,snapshot,_)=>DetailsSeasonsBar(itemUrl:snapshot.$2.url,current:snapshot.$2,onOpen:opened.add))))),
        )));
        await _wait(t,()=>_raw(_page,primary:true).evaluate().length==1&&_raw(_shared,primary:true).evaluate().length==2&&work.opened.contains(posterNames[_bad]!),'$tag initial primary/held error',witness);
        await _settleArtwork(t);verifyMetadata();expect(service.calls,isEmpty);
        expect(_owner(6),findsNothing,reason:'blank season deliberately outside initial scroll cache');expectDefault(_page,0);expectDefault(_coldPage,0);
        verifyOwner(1,_page,Alignment.center,displaying:_page);verifyOwner(2,_shared,const Alignment(0,-.5),displaying:_shared);verifyOwner(3,_shared,Alignment.center,displaying:_shared);verifyOwner(4,_bad,Alignment.center,displaying:_bad);
        expect(_raw(_bad,primary:true),findsNothing);expect(work.reads[posterNames[_bad]]??0,0);
        final pageHash=await verify('initial-page',_page),sharedHash=await verify('initial-shared',_shared,count:2);
        final initialBacking=t.widget<RawImage>(_raw(_page,primary:true)).image!.clone();pageBacking=initialBacking;
        await paint('initial-held');
        expect(find.text('الموسم 1').hitTestable(),findsOneWidget);await t.tap(find.text('الموسم 1').hitTestable());expect(opened,isEmpty);
        await move('المواسم التالية',6);
        await _wait(t,()=>_raw(_far,primary:true).evaluate().length==1&&_raw(_page,primary:false).evaluate().length==1,'$tag far and warm default blank fallback',witness);
        await t.pump(const Duration(milliseconds:1050));await t.pump();verifyOwner(5,_far,Alignment.center,displaying:_far);verifyOwner(6,'',const Alignment(0,-.5));
        await verify('far',_far);expect(await verify('warm-default',_page,primary:false),pageHash);
        expect(t.widget<RawImage>(_raw(_page,primary:false)).image!.isCloneOf(initialBacking),isTrue);initialBacking.dispose();pageBacking=null;
        expectDefault(_page,0);await paint('far-warm-fallback');
        final fifth=find.text('الموسم 5');expect(fifth.hitTestable(),findsOneWidget);await t.tap(fifth.hitTestable());expect(opened,[catalog.items[5]!]);
        await move('المواسم السابقة',1);expect(await verify('back-shared',_shared,count:2),sharedHash);expect(await verify('back-current',_page),pageHash);await paint('back');
        final retainedBar=t.element(find.byType(DetailsSeasonsBar));
        final revised=_show(1,local:true,banner:_coldPage);
        expect(revised,current.value.$2,reason:'Banner-only metadata retains the catalogue identity.');
        service.currentOverride=_alternate;current.value=(current.value.$1+1,revised);await t.pump();
        expect(t.element(find.byType(DetailsSeasonsBar)),same(retainedBar));
        expect(t.widget<DetailsSeasonsBar>(find.byType(DetailsSeasonsBar)).current.bannerUrl,_coldPage);
        await _wait(t,()=>_raw(_alternate,primary:true).evaluate().length==1,'$tag revised current cached art',witness);
        await _settleArtwork(t);verifyOwner(1,_coldPage,Alignment.center,displaying:_alternate);await verify('revised-current',_alternate);verifyMetadata();expect(service.calls,isEmpty);expect(_leaf(_coldPage,primary:true),findsNothing);expect(work.opened,isNot(contains(posterNames[_coldPage]!)));await paint('revised');
        await move('المواسم التالية',6);
        await _wait(t,()=>defaultWork.opened.contains(defaultNames[_coldPage]!),'$tag held cold page fallback',witness);
        expect(_leaf(_coldPage,primary:false),findsOneWidget);expect(_raw(_coldPage,primary:false),findsNothing);expect(defaultWork.reads[defaultNames[_coldPage]]??0,0);
        _assertLeaf(t.widget<OctoImage>(_leaf(_coldPage,primary:false)),_coldPage,primary:false,native:nativeFallback);await paint('cold-fallback-held');
        coldGate.complete();await _wait(t,()=>_raw(_coldPage,primary:false).evaluate().length==1,'$tag actual cold default loader frame',witness);await t.pump(const Duration(milliseconds:1050));await t.pump();
        final coldHash=await verify('cold-default',_coldPage,primary:false,defaultDecodes:1);expectDefault(_page,0);
        final coldOpens=defaultOpens(_coldPage);
        final coldBacking=t.widget<RawImage>(_raw(_coldPage,primary:false)).image!.clone();
        pageBacking=coldBacking;
        await paint('cold-fallback');
        final leaf=t.widget<OctoImage>(_leaf(_bad,primary:true));final configuration=createLocalImageConfiguration(t.element(_leaf(_bad,primary:true)));final stream=leaf.image.resolve(configuration);
        final listener=ImageStreamListener((info,_) {invalidFrames++;info.dispose();},onError:(Object e,StackTrace? _){errors++;});badStream=stream;badListener=listener;stream.addListener(listener);expect(leaf.image.resolve(configuration).completer,same(stream.completer));
        badGate.complete();await _wait(t,()=>errors>0&&service.calls.length==1&&_raw(_coldPage,primary:false).evaluate().length==2,'$tag malformed season reaches page fallback',witness);
        expect(errors,1);expect(invalidFrames,0);expect(service.calls,[4]);expect(_raw(_bad,primary:true),findsNothing);
        expect(find.descendant(of:_owner(4),matching:_raw(_coldPage,primary:false),skipOffstage:false),findsOneWidget);expect(find.descendant(of:_owner(6),matching:_raw(_coldPage,primary:false),skipOffstage:false),findsOneWidget);
        stream.removeListener(listener);badStream=null;badListener=null;expectPoster(_bad);
        await t.pump(const Duration(milliseconds:1050));await t.pump();expect(await verify('error-default',_coldPage,primary:false,count:2,defaultDecodes:1),coldHash);
        expect(defaultOpens(_coldPage),coldOpens,reason:'Second fallback must reuse the existing decoded default-cache file.');
        for(final frame in t.widgetList<RawImage>(_raw(_coldPage,primary:false))){expect(frame.image!.isCloneOf(coldBacking),isTrue);}
        coldBacking.dispose();pageBacking=null;
        await paint('error-fallback');
        container.read(seasonsBarStyleProvider.notifier).select(SeasonsBarStyle.pills);await t.pumpAndSettle();expect(find.byType(FallbackPosterImage),findsNothing);expect(find.byType(OctoImage),findsNothing);expect(store.settings[SeasonsBarStyleNotifier.storageKey],'pills');
        verifyMetadata();expect(service.calls,[4]);expect(opened,[catalog.items[5]!]);
        for(final url in [_page,_shared,_far,_alternate,_bad]) {expectPoster(url);}expect(work.opened,isNot(contains(posterNames[_coldPage]!)));expectDefault(_page,0);expectDefault(_coldPage,1);expect(defaultOpens(_coldPage),coldOpens);await paint('pills-retired');expect(t.takeException(),isNull);
      } finally {
        if(!badGate.isCompleted) badGate.complete();if(!coldGate.isCompleted) coldGate.complete();if(badStream!=null&&badListener!=null) badStream!.removeListener(badListener!);pageBacking?.dispose();
        await t.pumpWidget(const SizedBox.shrink());await t.pump();container.dispose();current.dispose();posterCacheManager.store.fileSystem=oldPosterFiles;defaultCache.store.fileSystem=oldDefaultFiles;artworkFallbackEnabled.value=oldFallback;malArtworkUnreachable.value=oldReachability;imageCache..clear()..clearLiveImages();t.view.reset();
      }
    },variant:TargetPlatformVariant.only(platform));
  }
}
