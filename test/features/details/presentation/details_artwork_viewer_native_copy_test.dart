import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_artwork_viewer.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as package_file;
import 'package:file/local.dart';
import 'package:flutter/foundation.dart' show listEquals, debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const _stock=bool.fromEnvironment('STOCK_VIEWER_DISK_COPY');
class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override Future<String?> getTemporaryPath() async=>root;
  @override Future<String?> getApplicationSupportPath() async=>root;
  @override Future<String?> getApplicationDocumentsPath() async=>root;
}
class _MeasuredFile implements package_file.File {
  _MeasuredFile(this.delegate,this.lengthBytes);
  final package_file.File delegate;
  final int lengthBytes;
  int reads=0;
  int bytes=0;
  @override String get path=>delegate.path;
  @override package_file.FileSystem get fileSystem=>delegate.fileSystem;
  @override Future<Uint8List> readAsBytes() async {
    reads++;
    final value=await delegate.readAsBytes();
    bytes+=value.length;
    return value;
  }
  @override dynamic noSuchMethod(Invocation invocation)=>super.noSuchMethod(invocation);
}
class _ViewerCache extends BaseCacheManager with ImageCacheManager {
  final files=<String,_MeasuredFile>{};
  final scripts=<String,Stream<FileResponse> Function(bool)>{};
  final requests=<({String url,String? key,Map<String,String>? headers,bool progress})>[];
  final delivered=<String,int>{};
  int count(String url)=>requests.where((r)=>r.url==url).length;
  @override Stream<FileResponse> getFileStream(String url,{String? key,Map<String,String>? headers,bool withProgress=false}) async* {
    requests.add((url:url,key:key,headers:headers,progress:withProgress));
    final script=scripts[url];
    final Stream<FileResponse> stream;
    if(script!=null) { stream=script(withProgress); }
    else {
      final file=files[url];
      if(file==null) throw StateError('Unlisted viewer fixture');
      stream=Stream<FileResponse>.value(FileInfo(file,FileSource.Cache,DateTime(2099),url));
    }
    await for(final event in stream) {
      if(event is FileInfo) delivered.update(url,(v)=>v+1,ifAbsent:()=>1);
      yield event;
    }
  }
  @override dynamic noSuchMethod(Invocation invocation)=>super.noSuchMethod(invocation);
}
_MeasuredFile _file(Directory folder,String name,Uint8List bytes)=>_MeasuredFile(const LocalFileSystem().file('${folder.path}/$name')..writeAsBytesSync(bytes),bytes.length);
Uint8List _jpeg(int width,int height,int seed) {
  final rgba=Uint8List(width*height*4);
  var s=seed;
  for(var i=0;i<rgba.length;i+=4) {
    s=(s*1664525+1013904223)&0xffffffff;
    rgba[i]=s>>24;rgba[i+1]=s>>16;rgba[i+2]=s>>8;rgba[i+3]=255;
  }
  return img.encodeJpg(img.Image.fromBytes(width:width,height:height,bytes:rgba.buffer,order:img.ChannelOrder.rgba),quality:93);
}
Uint8List _gif(int width,int height,img.ColorRgb8 first,img.ColorRgb8 second) {
  final encoder=img.GifEncoder(repeat:0);
  encoder.addFrame(img.fill(img.Image(width:width,height:height),color:first),duration:8);
  encoder.addFrame(img.fill(img.Image(width:width,height:height),color:second),duration:8);
  return encoder.finish()!;
}
Future<Uint8List> _rgba(ui.Image image) async=>Uint8List.sublistView((await image.toByteData(format:ui.ImageByteFormat.rawRgba))!);
Future<List<String>> _gifHashes(Uint8List encoded) async {
  final codec=await ui.instantiateImageCodec(encoded);
  final hashes=<String>[];
  try {
    expect(codec.frameCount,2);
    expect(codec.repetitionCount,-1);
    for(var i=0;i<2;i++) {
      final frame=await codec.getNextFrame();
      try {expect(frame.duration,const Duration(milliseconds:80));hashes.add(sha256.convert(await _rgba(frame.image)).toString());}
      finally{frame.image.dispose();}
    }
  }finally{codec.dispose();}
  expect(hashes.toSet(),hasLength(2));
  return hashes;
}
final _viewer=find.byType(InteractiveViewer);
Finder _frame(int w,int h)=>find.descendant(of:_viewer,matching:find.byWidgetPredicate((widget)=>widget is RawImage&&widget.image?.width==w&&widget.image?.height==h));
Finder _art(String url)=>find.descendant(of:_viewer,matching:find.byWidgetPredicate((widget)=>widget is OctoImage&&widget.image is CachedNetworkImageProvider&&(widget.image as CachedNetworkImageProvider).url==url));
Future<void> _wait(WidgetTester tester,bool Function() ready) async {
  for(var i=0;i<240&&!ready();i++) {
    await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:8)));
    await tester.pump(const Duration(milliseconds:20));
  }
  expect(ready(),isTrue,reason:'viewer fixture did not settle');
}
Future<void> _open(WidgetTester tester,MultimediaItem item) async {
  await tester.pumpWidget(MaterialApp(locale:const Locale('ar'),localizationsDelegates:AppLocalizations.localizationsDelegates,supportedLocales:AppLocalizations.supportedLocales,home:Scaffold(body:Builder(builder:(context)=>TextButton(onPressed:()=>unawaited(showDetailsArtworkViewer(context,item)),child:const Text('open fixture'))))));
  await tester.tap(find.text('open fixture'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds:220));
  expect(_viewer,findsOneWidget);
}
Future<void> _close(WidgetTester tester) async {
  await tester.tap(find.byTooltip('إغلاق الصورة').hitTestable());
  await tester.pump();
  await tester.pump(const Duration(milliseconds:250));
  expect(_viewer,findsNothing);
}
Future<String> _verify(WidgetTester tester,{required String url,required Uint8List encoded,required int w,required int h,required bool native,required FilterQuality quality,required _MeasuredFile file,required String tag}) async {
  await _wait(tester,()=>_frame(w,h).evaluate().isNotEmpty);
  await tester.pump(const Duration(seconds:2));
  await tester.pump();
  final art=tester.widget<OctoImage>(_art(url));
  expect(art.image,isA<CachedNetworkImageProvider>());
  expect(art.image is QueuedPosterImageProvider,native);
  expect((art.image as CachedNetworkImageProvider).cacheManager,isNull);
  expect(art.image, CachedNetworkImageProvider(url));
  expect(art.fit,BoxFit.contain);
  expect(art.filterQuality,quality);
  expect(art.fadeInDuration,const Duration(milliseconds:500));
  expect(art.fadeOutDuration,const Duration(seconds:1));
  expect(art.gaplessPlayback,isFalse);
  final actual=tester.widget<RawImage>(_frame(w,h)).image!;
  final result=(await tester.runAsync(()async{
    final codec=await ui.instantiateImageCodec(encoded);
    final expected=(await codec.getNextFrame()).image;
    try {final bytes=await _rgba(actual);final reference=await _rgba(expected);return (same:listEquals(bytes,reference),size:(expected.width,expected.height),hash:sha256.convert(bytes).toString());}
    finally{expected.dispose();codec.dispose();}
  }))!;
  expect(result.size,(w,h));expect(result.same,isTrue,reason:'full-source exact RGBA');
  debugPrintSynchronously('VIEWER_DISK_COPY $tag $url decoded=${w}x$h reads=${file.reads} bytes=${file.bytes} rgba=${result.hash}');
  return result.hash;
}
void main(){
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform oldPaths;
  late BaseCacheManager oldManager;
  setUpAll(()async{
    root=await Directory.systemTemp.createTemp('details-viewer-copy-');
    oldPaths=PathProviderPlatform.instance;
    PathProviderPlatform.instance=_Paths(root.path);
    oldManager=CachedNetworkImageProvider.defaultCacheManager;
    try{await oldManager.getFileFromCache('viewer-copy-init');}catch(_){}
  });
  tearDownAll(()async{
    CachedNetworkImageProvider.defaultCacheManager=oldManager;
    PathProviderPlatform.instance=oldPaths;
    await root.delete(recursive:true);
  });
  _ViewerCache install(WidgetTester tester){
    final manager=_ViewerCache();
    CachedNetworkImageProvider.defaultCacheManager=manager;
    imageCache..clear()..clearLiveImages();
    tester.view.physicalSize=const Size(390,844);
    tester.view.devicePixelRatio=1;
    addTearDown((){
      imageCache..clear()..clearLiveImages();
      CachedNetworkImageProvider.defaultCacheManager=oldManager;
      tester.view.reset();
    });
    return manager;
  }
  for(final platform in [TargetPlatform.android,TargetPlatform.iOS,TargetPlatform.windows]) {
    final native=!_stock&&platform!=TargetPlatform.windows;
    testWidgets('full-source viewer native encoded parity static refresh ($platform)',(tester)async{
      final manager=install(tester);
      final folder=root.createTempSync('static-${platform.name}-');
      const preview='https://viewer-copy.fixture.invalid/catalogue.jpg';
      const full='https://viewer-copy.fixture.invalid/full.jpg';
      final previewBytes=_jpeg(256,384,11), fullBytes=_jpeg(960,1440,12), newBytes=_jpeg(1024,1536,13);
      final previewFile=manager.files[preview]=_file(folder,'preview.jpg',previewBytes);
      final first=_file(folder,'full.jpg',fullBytes), replacement=_file(folder,'refresh.jpg',newBytes);
      final start=Completer<void>(),sameGate=Completer<void>(),change=Completer<void>(),after304=Completer<void>();
      addTearDown((){for(final gate in [start,sameGate,change]){if(!gate.isCompleted)gate.complete();}});
      manager.scripts[full]=(progress)async*{
        await start.future;
        if(progress)yield DownloadProgress(full,fullBytes.length,128);
        yield FileInfo(first,FileSource.Cache,DateTime(2000),full);
        await sameGate.future;
        yield FileInfo(first,FileSource.Online,DateTime(2099),full,statusCode:304);
        after304.complete();
        await change.future;
        yield FileInfo(replacement,FileSource.Online,DateTime(2099),full,statusCode:200);
      };
      final item=MultimediaItem(title:'صورة تجريبية',url:'https://viewer-copy.fixture.invalid/title',posterUrl:preview,fullPosterUrl:full);
      final tag=platform.name;
      await _open(tester,item);
      await _verify(tester,url:preview,encoded:previewBytes,w:256,h:384,native:native,quality:FilterQuality.medium,file:previewFile,tag:tag);
      expect(manager.count(full),1);
      expect(manager.count(preview),1);
      expect(previewFile.reads,native?0:1);
      expect(previewFile.bytes,native?0:previewBytes.length);
      final primary=tester.widget<OctoImage>(_art(full));
      const originalKey=CachedNetworkImageProvider(full);
      expect(primary.image,originalKey);
      final stream=originalKey.resolve(ImageConfiguration.empty);
      expect(stream.completer,same(primary.image.resolve(ImageConfiguration.empty).completer));
      final chunks=<int>[];
      final listener=ImageStreamListener((info,_)=>info.dispose(),onChunk:(event)=>chunks.add(event.cumulativeBytesLoaded));
      stream.addListener(listener);
      late String newHash;
      try{
        start.complete();
        final oldHash=await _verify(tester,url:full,encoded:fullBytes,w:960,h:1440,native:native,quality:FilterQuality.high,file:first,tag:'$tag initial');
        expect(chunks,[128]);
        expect(first.reads,native?0:1);
        expect(first.bytes,native?0:fullBytes.length);
        expect(_frame(256,384),findsNothing,reason:'placeholder unmounts after its real fade');
        sameGate.complete();
        await _wait(tester,()=>after304.isCompleted&&first.reads==(native?0:2));
        final unchanged=await _verify(tester,url:full,encoded:fullBytes,w:960,h:1440,native:native,quality:FilterQuality.high,file:first,tag:'$tag 304');
        expect(unchanged,oldHash);
        expect(first.bytes,native?0:fullBytes.length*2);
        change.complete();
        newHash=await _verify(tester,url:full,encoded:newBytes,w:1024,h:1536,native:native,quality:FilterQuality.high,file:replacement,tag:'$tag 200');
        expect(newHash,isNot(oldHash));
        expect(replacement.reads,native?0:1);
        expect(replacement.bytes,native?0:newBytes.length);
        expect(manager.delivered[full],3);
        expect(manager.count(full),1);
        expect(manager.requests.every((r)=>r.progress&&r.key==null&&r.headers==null),isTrue);
        final middle=tester.getCenter(_viewer);
        final left=await tester.startGesture(middle-const Offset(20,0),pointer:1);
        final right=await tester.startGesture(middle+const Offset(20,0),pointer:2);
        await left.moveTo(middle-const Offset(36,0));await right.moveTo(middle+const Offset(42,0));await tester.pump();
        await left.moveTo(middle-const Offset(75,0));await right.moveTo(middle+const Offset(80,0));await tester.pump();
        expect(find.descendant(of:_viewer,matching:find.byWidgetPredicate((w)=>w is Transform&&w.transform.getMaxScaleOnAxis()>1.15)),findsWidgets);
        await left.up();await right.up();await tester.pumpAndSettle();
        expect(await _verify(tester,url:full,encoded:newBytes,w:1024,h:1536,native:native,quality:FilterQuality.high,file:replacement,tag:'$tag zoom'),newHash);
      }finally{stream.removeListener(listener);}
      await _close(tester);await tester.pump();
      expect(imageCache.statusForKey(originalKey).live,isFalse);
      expect(imageCache.statusForKey(originalKey).keepAlive,isTrue);
      await _open(tester,item);
      expect(await _verify(tester,url:full,encoded:newBytes,w:1024,h:1536,native:native,quality:FilterQuality.high,file:replacement,tag:'$tag warm'),newHash);
      expect(manager.count(full),1);expect(manager.count(preview),1);
      expect(replacement.reads,native?0:1);
      await _close(tester);
      expect(tester.takeException(),isNull);
      await tester.pumpWidget(const SizedBox.shrink());await tester.pump();
    },variant:TargetPlatformVariant.only(platform),timeout:const Timeout(Duration(seconds:70)));
    testWidgets('full-source viewer native encoded parity animated refresh ($platform)',(tester)async {
      final manager=install(tester);
      final folder=root.createTempSync('animated-${platform.name}-');
      const full='https://viewer-copy.fixture.invalid/animated.gif';
      final firstBytes=_gif(16,24,img.ColorRgb8(197,23,73),img.ColorRgb8(18,171,210));
      final nextBytes=_gif(20,30,img.ColorRgb8(40,146,74),img.ColorRgb8(210,132,18));
      final first=_file(folder,'first.gif',firstBytes), next=_file(folder,'next.gif',nextBytes);
      final change=Completer<void>();
      addTearDown((){if(!change.isCompleted)change.complete();});
      manager.scripts[full]=(_)async*{
        yield FileInfo(first,FileSource.Cache,DateTime(2000),full);
        await change.future;
        yield FileInfo(next,FileSource.Online,DateTime(2099),full,statusCode:200);
      };
      final item=MultimediaItem(title:'صورة متحركة',url:'https://viewer-copy.fixture.invalid/gif-title',posterUrl:full,fullPosterUrl:full);
      final expectedFirst=(await tester.runAsync(()=>_gifHashes(firstBytes)))!;
      final expectedNext=(await tester.runAsync(()=>_gifHashes(nextBytes)))!;
      Future<void> observe(int w,int h,List<String> expected)async{
        await _wait(tester,()=>_frame(w,h).evaluate().isNotEmpty);
        final sequence=<String>[];
        for(var i=0;i<120&&sequence.length<4;i++){
          await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:6)));
          await tester.pump(const Duration(milliseconds:40));
          if(_frame(w,h).evaluate().isEmpty)continue;
          final actual=tester.widget<RawImage>(_frame(w,h).first).image!.clone();
          try{
            final hash=(await tester.runAsync(()async=>sha256.convert(await _rgba(actual)).toString()))!;
            expect(expected,contains(hash),reason:'every visible animated frame equals decoded reference');
            if(sequence.isEmpty||sequence.last!=hash)sequence.add(hash);
          }finally{actual.dispose();}
        }
        expect(sequence.length,greaterThanOrEqualTo(4),reason:'not reduced to a static first frame; repeated animated cycles');
        expect(sequence.toSet(),expected.toSet());
        debugPrintSynchronously('VIEWER_DISK_GIF ${platform.name} ${w}x$h hashes=${(sequence.toSet().toList()..sort()).join(',')}');
      }
      await _open(tester,item);
      expect(tester.widget<OctoImage>(_art(full)).image is QueuedPosterImageProvider,native);
      expect(tester.widget<OctoImage>(_art(full)).image,CachedNetworkImageProvider(full));
      await observe(16,24,expectedFirst);
      expect(first.reads,native?0:1);
      expect(first.bytes,native?0:firstBytes.length);
      change.complete();
      await observe(20,30,expectedNext);
      expect(next.reads,native?0:1);
      expect(next.bytes,native?0:nextBytes.length);
      expect(manager.count(full),1);
      expect(manager.delivered[full],2);
      await _close(tester);
      expect(tester.takeException(),isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },variant:TargetPlatformVariant.only(platform),timeout:const Timeout(Duration(seconds:60)));
    testWidgets('full-source viewer native encoded parity uncached error fallback ($platform)',(tester)async {
      final manager=install(tester);
      final folder=root.createTempSync('failure-${platform.name}-');
      const full='https://viewer-copy.fixture.invalid/unavailable.jpg';
      const preview='https://viewer-copy.fixture.invalid/fallback.jpg';
      final encoded=_jpeg(256,384,31);
      final local=_file(folder,'fallback.jpg',encoded);
      final start=Completer<void>();
      addTearDown((){if(!start.isCompleted)start.complete();});
      manager.scripts[full]=(_)=>Stream<FileResponse>.error(StateError('fixture unavailable before FileInfo'));
      manager.scripts[preview]=(progress)async*{
        await start.future;
        if(progress)yield DownloadProgress(preview,encoded.length,128);
        yield FileInfo(local,FileSource.Online,DateTime(2099),preview);
      };
      final item=MultimediaItem(title:'صورة احتياطية',url:'https://viewer-copy.fixture.invalid/error-title',posterUrl:preview,fullPosterUrl:full);
      await _open(tester,item);
      await _wait(tester,()=>manager.count(full)==1&&manager.count(preview)==1);
      expect(find.descendant(of:_viewer,matching:find.byType(CircularProgressIndicator)),findsWidgets);
      start.complete();
      final hash=await _verify(tester,url:preview,encoded:encoded,w:256,h:384,native:native,quality:FilterQuality.medium,file:local,tag:'${platform.name} error');
      expect(find.text('تعذر تحميل الصورة'),findsNothing);
      expect(manager.count(preview),1,reason:'pending and error alternate share key');
      expect(local.reads,native?0:1);
      expect(local.bytes,native?0:encoded.length);
      await _close(tester);await tester.pump();
      await _open(tester,item);
      await _wait(tester,()=>manager.count(full)==2);
      expect(await _verify(tester,url:preview,encoded:encoded,w:256,h:384,native:native,quality:FilterQuality.medium,file:local,tag:'${platform.name} error-warm'),hash);
      expect(manager.count(preview),1);
      expect(local.reads,native?0:1);
      await _close(tester);
      expect(tester.takeException(),isNull);
      await tester.pumpWidget(const SizedBox.shrink());await tester.pump();
    },variant:TargetPlatformVariant.only(platform),timeout:const Timeout(Duration(seconds:60)));
  }
}
