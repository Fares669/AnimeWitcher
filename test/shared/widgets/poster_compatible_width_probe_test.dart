import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show listEquals,debugPrintSynchronously;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import '../../support/test_fonts.dart';
const _stock=bool.fromEnvironment('STOCK_COMPATIBLE_WIDTH_PROBES');
const _capture=ValueKey('compatible-poster-frame');
const _loading=ValueKey('compatible-poster-loading');
const _failure=ValueKey('compatible-poster-error');
const _widths=<int?>[null,400,448,512,576,640,704,384];
String _url(TargetPlatform p,String kind)=>'https://compatible-width.fixture.invalid/${p.name}/$kind.png';
class _ProbeCache extends ImageCache {
  bool capturing=false;
  final probes=<Object>[];
  final loads=<Object>[];
  @override ImageCacheStatus statusForKey(Object key){
    if(capturing&&StackTrace.current.toString().contains('_FallbackPosterImageState._isWidthCached')) probes.add(key);
    return super.statusForKey(key);
  }
  @override ImageStreamCompleter? putIfAbsent(Object key,ImageStreamCompleter Function() loader,{ImageErrorListener? onError})=>super.putIfAbsent(key,(){if(capturing)loads.add(key);return loader();},onError:onError);
}
class _ProbeBinding extends AutomatedTestWidgetsFlutterBinding {
  @override ImageCache createImageCache()=>_ProbeCache();
}
class _Paths extends PathProviderPlatform {
  _Paths(this.root); final String root;
  @override Future<String?> getTemporaryPath() async=>root;
  @override Future<String?> getApplicationSupportPath() async=>root;
}
class _Artwork implements ArtworkFallbackService {
  _Artwork(this.alternate); final String alternate;int requests=0;
  final response=Completer<String?>();
  @override String? cachedAnimeResolution(int malId,{required bool preferBanner})=>null;
  @override String? cachedTitleResolution(String title)=>null;
  @override Future<String?> posterFor(int malId) {expect(malId,700777);requests++;return response.future;}
  @override dynamic noSuchMethod(Invocation i)=>throw StateError('Unexpected fallback invocation ${i.memberName}');
}
Future<Uint8List> _fixture(bool changed) async {
  final r=ui.PictureRecorder();
  final canvas=Canvas(r);
  canvas.drawColor(changed?const Color(0xffad6745):const Color(0xff325594),BlendMode.src);
  for(var i=0;i<29;i++) canvas.drawRect(Rect.fromLTWH(i*24.3,i*36.7,116.4,167.8),Paint()..color=Color(0xff000000|(((i+1)*0x543211)&0xffffff)));
  canvas.drawCircle(const Offset(560,735),182.6,Paint()..color=changed?const Color(0xfff64393):const Color(0xff59ae74));
  final p=r.endRecording(),image=p.toImageSync(800,1200);p.dispose();
  try{return Uint8List.sublistView((await image.toByteData(format:ui.ImageByteFormat.png))!);}finally{image.dispose();}
}
Future<ui.Image> _decoded(Uint8List bytes,int? width) async {
  final codec=await ui.instantiateImageCodec(bytes,targetWidth:width,allowUpscaling:false);
  try{return (await codec.getNextFrame()).image;}finally{codec.dispose();}
}
Future<Uint8List> _rgba(ui.Image image) async=>Uint8List.sublistView((await image.toByteData(format:ui.ImageByteFormat.rawRgba))!);
Future<String> _paint(WidgetTester t) async {
  final boundary=t.renderObject<RenderRepaintBoundary>(find.byKey(_capture));
  return (await t.runAsync(() async {final image=await boundary.toImage(pixelRatio:1);try{return sha256.convert(await _rgba(image)).toString();}finally{image.dispose();}}))!;
}
Future<void> _wait(WidgetTester t,bool Function() ready,String phase) async {
  var attempts=0;
  for(;attempts<250&&!ready();attempts++){await t.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:8)));await t.pump();}
  debugPrintSynchronously('COMPAT_WIDTH_READY $phase ready=${ready()} polls=$attempts');expect(ready(),isTrue,reason:phase);
  await t.pump(const Duration(milliseconds:160));await t.pumpAndSettle();
}
void main(){
  _ProbeBinding();
  late Directory dir;late PathProviderPlatform originalPaths;late Uint8List art,alternateArt;
  setUpAll(() async {
    dir=await Directory.systemTemp.createTemp('aw-width-probes-');originalPaths=PathProviderPlatform.instance;PathProviderPlatform.instance=_Paths(dir.path);
    final font=FontLoader(AppTheme.appFontFamily);for(final weight in ['Regular','Medium','SemiBold','Bold']){font.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));}await font.load();await TestFonts.loadFamily('MaterialIcons',[TestFonts.materialFont('MaterialIcons-Regular.otf')]);
    art=await _fixture(false);alternateArt=await _fixture(true);
    for(final p in [TargetPlatform.android,TargetPlatform.windows]){
      await posterCacheManager.putFile(_url(p,'main'),art,fileExtension:'png',maxAge:const Duration(hours:1));
      await posterCacheManager.putFile(_url(p,'alt'),alternateArt,fileExtension:'png',maxAge:const Duration(hours:1));
      await posterCacheManager.putFile(_url(p,'bad'),Uint8List.fromList([1,2,3,4]),fileExtension:'png',maxAge:const Duration(hours:1));
    }
  });
  tearDownAll(() async {try{await posterCacheManager.dispose();await dir.delete(recursive:true);}finally{PathProviderPlatform.instance=originalPaths;}});
  for(final platform in [TargetPlatform.android,TargetPlatform.windows]){
    testWidgets('compatible decoded widths skip losing real cache-key probes $platform',(t) async {
      final tag=platform.name,main=_url(platform,'main'),alt=_url(platform,'alt'),bad=_url(platform,'bad');
      final cache=imageCache as _ProbeCache;
      final oldQuality=highQualityArtwork.value,oldFallback=artworkFallbackEnabled.value,oldHost=malArtworkUnreachable.value;
      highQualityArtwork.value=false;artworkFallbackEnabled.value=false;malArtworkUnreachable.value=false;cache..clear()..clearLiveImages();
      t.view.physicalSize=const Size(430,800);t.view.devicePixelRatio=1;
      final theme=AppTheme.createPaletteTheme(AppTheme.oceanPalette);final service=_Artwork(alt);
      final keys=<(String,int?),Object>{};final hashes=<(String,int?),String>{};final backing=<(String,int?),ui.Image>{};
      final gates=<({Completer<ImageInfo> gate,ui.Image image})>[];
      Future<Object> keyFor(String url,int? width) async=>keys[(url,width)]??=await ResizeImage.resizeIfNeeded(width,null,CachedNetworkImageProvider(url,cacheManager:posterCacheManager)).obtainKey(ImageConfiguration.empty);
      Finder raw()=>find.byWidgetPredicate((w)=>w is RawImage&&w.image!=null);
      ui.Image pixels()=>t.widget<RawImage>(raw()).image!;
      OctoImage leaf()=>t.widget<OctoImage>(find.byType(OctoImage));
      Future<void> mount(String url,int? width,{required bool reuse,int? malId})=>t.pumpWidget(ProviderScope(overrides:[artworkFallbackServiceProvider.overrideWithValue(service)],child:MaterialApp(theme:theme,debugShowCheckedModeBanner:false,home:Scaffold(body:Center(child:RepaintBoundary(key:_capture,child:SizedBox(width:144,height:216,child:FallbackPosterImage(imageUrl:url,malId:malId,memCacheWidth:width,reuseDecodedCache:reuse,quietNativeDisk:true,width:144,height:216,placeholder:(_)=>const ColoredBox(key:_loading,color:Color(0xff18243e)),errorWidget:(_)=>const ColoredBox(key:_failure,color:Color(0xff4a2431))))))))));
      Future<void> unmount() async{await t.pumpWidget(const SizedBox.shrink());await t.pump();}
      Future<void> proveKey(String url,int? width) async {
        final image=leaf().image;final source=(image is ResizeImage?image.imageProvider:image) as CachedNetworkImageProvider;
        expect(source.url,url);expect(source.cacheManager,same(posterCacheManager));expect(source.headers,isNull);expect(source.cacheKey,isNull);
        if(width==null){expect(image,isNot(isA<ResizeImage>()));}else{final resize=image as ResizeImage;expect(resize.width,width);expect(resize.height,isNull);expect(resize.allowUpscaling,isFalse);}
        expect(await image.obtainKey(ImageConfiguration.empty),await keyFor(url,width));
        expect(leaf().fit,BoxFit.cover);expect(leaf().filterQuality,FilterQuality.medium);expect(leaf().fadeInDuration,const Duration(milliseconds:120));expect(leaf().fadeOutDuration,Duration.zero);expect(leaf().gaplessPlayback,isTrue);
      }
      Future<void> verify(String url,int? width,String phase,{required bool warm}) async {
        final w=width??800;
        await _wait(t,()=>raw().evaluate().length==1&&pixels().width==w,'$tag $phase');
        await proveKey(url,width);final frame=pixels();expect((frame.width,frame.height),(w,w*3~/2));expect(t.getSize(raw()),const Size(144,216));
        final pair=(url,width),original=backing[pair];
        if(warm){expect(original,isNotNull);expect(frame.isCloneOf(original!),isTrue,reason:'$phase reuse backing');}
        final rgba=(await t.runAsync(()=>_rgba(frame)))!,hash=sha256.convert(rgba).toString();
        if(hashes.containsKey(pair)){expect(hash,hashes[pair]);}else{
          final same=(await t.runAsync(() async {final expected=await _decoded(url==alt?alternateArt:art,width);try{return listEquals(rgba,await _rgba(expected));}finally{expected.dispose();}}))!;expect(same,isTrue);hashes[pair]=hash;
        }
        if(!warm){original?.dispose();backing[pair]=frame.clone();}
        debugPrintSynchronously('COMPAT_WIDTH_PIXELS $tag $phase ${url.split('/').last} width=$width ${frame.width}x${frame.height} rgba=$hash frame=${await _paint(t)}');
      }
      Future<void> evict(int? width) async {final key=await keyFor(main,width);cache.evict(key);await t.pump();expect(cache.statusForKey(key).untracked,isTrue);}
      Future<void> startCapture() async {cache.probes.clear();cache.loads.clear();cache.capturing=true;}
      Future<void> probes(String phase,String url,List<int?> expected,{required bool warm,int? selected}) async {
        cache.capturing=false;
        final expectedKeys=[for(final width in expected) await keyFor(url,width)];
        expect(cache.probes.length,greaterThanOrEqualTo(expectedKeys.length));expect(cache.probes.length%expectedKeys.length,0);
        final builds=cache.probes.length~/expectedKeys.length;
        for(var i=0;i<builds;i++)expect(cache.probes.sublist(i*expectedKeys.length,(i+1)*expectedKeys.length),expectedKeys,reason:'$tag $phase exact status probe sequence');
        final selectedKey=await keyFor(url,selected);
        expect(cache.loads.where((k)=>k==selectedKey).length,warm?0:1,reason:'$tag $phase actual key loader admission');
        if(warm)expect(cache.loads.where((k)=>keys.values.contains(k)),isEmpty);
        debugPrintSynchronously('COMPAT_WIDTH_WORK $tag $phase builds=$builds probes=${cache.probes.length} perBuild=${expected.length} sequence=$expected');
      }
      Future<void> choose(int request,int? selected,String phase,List<int?> expected,{bool warm=true}) async {
        await startCapture();await mount(main,request,reuse:true);await verify(main,selected,phase,warm:warm);await probes(phase,main,expected,warm:warm,selected:selected);
      }
      List<int?> stockSequence(int request)=>[request,null,400,448,512,576,640,704,384];
      Future<({Completer<ImageInfo> gate,ui.Image image})> hold400() async {
        final key=await keyFor(main,400),image=(await t.runAsync(()=>_decoded(art,400)))!;final gate=Completer<ImageInfo>();final pending=(gate:gate,image:image);gates.add(pending);
        var created=false;cache.putIfAbsent(key,(){created=true;return OneFrameImageStreamCompleter(gate.future);});expect(created,isTrue);
        expect(cache.statusForKey(key).pending,isTrue);expect(cache.statusForKey(key).live,isTrue);return pending;
      }
      try{
        for(final width in _widths){await mount(main,width,reuse:false);await verify(main,width,'seed-$width',warm:false);expect(cache.statusForKey(await keyFor(main,width)).keepAlive,isTrue);}
        for(final width in _widths)expect(cache.statusForKey(await keyFor(main,width)).keepAlive,isTrue);
        await unmount();await evict(384);
        for(final request in [384,352,360,368,376,384]){
          await choose(request,400,'responsive-$request',_stock?stockSequence(request):[request,400,if(request<384)384]);
        }
        await choose(512,512,'exact-hit',[512]);
        await unmount();await evict(400);
        await choose(384,448,'smallest-evicted',_stock?stockSequence(384):[384,400,448]);
        await unmount();final pending=await hold400();
        await startCapture();await mount(main,384,reuse:true);await t.pump();await proveKey(main,400);expect(find.byKey(_loading),findsOneWidget);expect(raw(),findsNothing);
        await probes('pending-live',main,_stock?stockSequence(384):[384,400],warm:true,selected:400);
        pending.gate.complete(ImageInfo(image:pending.image));
        await verify(main,400,'pending-live-ready',warm:false);
        await unmount();await evict(400);final pendingOnly=await hold400();cache.clearLiveImages();await t.pump();
        final p400=await keyFor(main,400);expect(cache.statusForKey(p400).pending,isTrue);expect(cache.statusForKey(p400).live,isFalse);expect(cache.statusForKey(p400).keepAlive,isFalse);
        await choose(384,448,'pending-only',_stock?stockSequence(384):[384,400,448]);
        pendingOnly.gate.complete(ImageInfo(image:pendingOnly.image));await t.pump();await t.pump();expect(cache.statusForKey(p400).keepAlive,isTrue);
        await startCapture();await mount(main,384,reuse:true);await verify(main,400,'pending-promoted',warm:false);await probes('pending-promoted',main,_stock?stockSequence(384):[384,400],warm:true,selected:400);
        await unmount();for(final width in _widths.whereType<int>())await evict(width);
        await choose(384,null,'full-only',_stock?stockSequence(384):[384,400,448,512,576,640,704,null]);
        await unmount();highQualityArtwork.value=true;
        await choose(384,384,'quality-partition',[384],warm:false);
        await unmount();highQualityArtwork.value=false;
        await mount(alt,400,reuse:false);await verify(alt,400,'alternate-seed',warm:false);await unmount();
        artworkFallbackEnabled.value=true;
        await mount(bad,384,reuse:true,malId:700777);
        await _wait(t,()=>service.requests==1&&find.byKey(_failure).evaluate().isNotEmpty,'$tag held malformed primary');
        debugPrintSynchronously('COMPAT_WIDTH_PIXELS $tag malformed ${await _paint(t)}');
        service.response.complete(alt);
        await verify(alt,400,'resolved-alternate',warm:true);expect(service.requests,1);
        expect(t.takeException(),isNull);
      }finally{
        cache.capturing=false;if(!service.response.isCompleted)service.response.complete(null);
        for(final pending in gates){if(!pending.gate.isCompleted)pending.gate.complete(ImageInfo(image:pending.image));}
        await unmount();for(final image in backing.values)image.dispose();cache..clear()..clearLiveImages();await t.pump();
        highQualityArtwork.value=oldQuality;artworkFallbackEnabled.value=oldFallback;malArtworkUnreachable.value=oldHost;t.view.reset();
      }
    },variant:TargetPlatformVariant.only(platform));
  }
}
