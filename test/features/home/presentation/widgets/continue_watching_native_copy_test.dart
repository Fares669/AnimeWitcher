import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/home/presentation/widgets/continue_watching_card.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as package_file;
import 'package:file/local.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously,listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const _stock=bool.fromEnvironment('STOCK_CONTINUE_DISK_COPY');
const _origin='https://continue-copy.fixture.invalid';
const _still='$_origin/shared.jpg',_banner='$_origin/banner.jpg',_poster='$_origin/poster.jpg',_live='$_origin/live.jpg',_replacement='$_origin/new.jpg',_unavailable='$_origin/404.jpg',_bad='$_origin/bad.jpg';
class _Paths extends PathProviderPlatform {
  _Paths(this.root);final String root;
  @override Future<String?> getTemporaryPath()async=>root;
  @override Future<String?> getApplicationSupportPath()async=>root;
  @override Future<String?> getApplicationDocumentsPath()async=>root;
}
class _MeasuredFile implements package_file.File {
  _MeasuredFile(this.delegate,this.encoded);
  final package_file.File delegate;
  final Uint8List encoded;
  int reads=0,bytes=0;
  @override String get path=>delegate.path;
  @override package_file.FileSystem get fileSystem=>delegate.fileSystem;
  @override Future<Uint8List> readAsBytes()async{reads++;final data=await delegate.readAsBytes();bytes+=data.length;return data;}
  @override dynamic noSuchMethod(Invocation invocation)=>super.noSuchMethod(invocation);
}
class _ResumeFiles extends BaseCacheManager with ImageCacheManager {
  final files=<String,_MeasuredFile>{};
  final scripts=<String,Stream<FileResponse> Function(bool)>{};
  final requested=<({String url,String? key,Map<String,String>? headers,bool progress})>[];
  final delivered=<String,int>{};
  int count(String url)=>requested.where((r)=>r.url==url).length;
  @override Stream<FileResponse> getFileStream(String url,{String? key,Map<String,String>? headers,bool withProgress=false})async*{
    requested.add((url:url,key:key,headers:headers,progress:withProgress));
    final script=scripts[url];
    final Stream<FileResponse> stream;
    if(script!=null){stream=script(withProgress);}else{
      final file=files[url];
      if(file==null)throw const HttpException('fixture unavailable');
      stream=Stream<FileResponse>.value(FileInfo(file,FileSource.Cache,DateTime(2099),url));
    }
    await for(final event in stream){if(event is FileInfo)delivered.update(url,(v)=>v+1,ifAbsent:()=>1);yield event;}
  }
  @override dynamic noSuchMethod(Invocation invocation)=>super.noSuchMethod(invocation);
}
Uint8List _jpeg(int seed,{int height=540}){
  const width=960;final source=Uint8List(width*height*4);var state=seed;
  for(var i=0;i<source.length;i+=4){state=(state*1664525+1013904223)&0xffffffff;source[i]=state>>24;source[i+1]=state>>16;source[i+2]=state>>8;source[i+3]=255;}
  return img.encodeJpg(img.Image.fromBytes(width:width,height:height,bytes:source.buffer,order:img.ChannelOrder.rgba),quality:93);
}
_MeasuredFile _write(Directory folder,String name,Uint8List bytes)=>_MeasuredFile(const LocalFileSystem().file('${folder.path}/$name')..writeAsBytesSync(bytes),bytes);
Future<Uint8List> _rgba(ui.Image image)async=>Uint8List.sublistView((await image.toByteData(format:ui.ImageByteFormat.rawRgba))!);
Finder _row(int i)=>find.byKey(ValueKey('resume-copy-$i'));
CachedNetworkImageProvider _source(OctoImage widget){final p=widget.image;return (p is ResizeImage?p.imageProvider:p) as CachedNetworkImageProvider;}
int? _width(OctoImage widget){final p=widget.image;return p is ResizeImage?p.width:null;}
Finder _leaf(int i,String url)=>find.descendant(of:_row(i),matching:find.byWidgetPredicate((w)=>w is OctoImage&&_source(w).url==url));
Finder _raw(int i,String url)=>find.descendant(of:_leaf(i,url),matching:find.byWidgetPredicate((w)=>w is RawImage&&w.image!=null));
Future<void> _wait(WidgetTester tester,bool Function() ready)async{
  for(var i=0;i<220&&!ready();i++){await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:8)));await tester.pump(const Duration(milliseconds:20));}
  expect(ready(),isTrue,reason:'resume image fixture did not settle');
}
Future<String> _verify(WidgetTester tester,{required int row,required String url,required _MeasuredFile file,required double logicalWidth,required bool native,required String tag})async{
  await _wait(tester,()=>_raw(row,url).evaluate().isNotEmpty);
  await tester.pump(const Duration(seconds:2));await tester.pump();
  final widget=tester.widget<OctoImage>(_leaf(row,url));
  final source=_source(widget);final width=_width(widget);
  expect(source,CachedNetworkImageProvider(url));expect(source.cacheManager,isNull);expect(source.cacheKey,isNull);expect(source.headers,isNull);
  expect(source is QueuedPosterImageProvider,native&&width!=null);
  if(source is QueuedPosterImageProvider)expect(source.reportProgress,isTrue);
  final actualKey=await widget.image.obtainKey(ImageConfiguration.empty);
  final referenceKey=await ResizeImage.resizeIfNeeded(width,null,CachedNetworkImageProvider(url)).obtainKey(ImageConfiguration.empty);
  expect(actualKey,referenceKey);expect(actualKey.hashCode,referenceKey.hashCode);
  expect(width,artworkDisplayDecodeWidth(paintedWidth:logicalWidth,devicePixelRatio:tester.view.devicePixelRatio,highQuality:highQualityArtwork.value,sizeHighQualityToDisplay:true));
  expect(widget.fit,BoxFit.cover);expect(widget.filterQuality,FilterQuality.medium);expect(widget.fadeInDuration,const Duration(milliseconds:500));expect(widget.fadeOutDuration,const Duration(seconds:1));expect(widget.gaplessPlayback,isFalse);
  final raw=tester.widget<RawImage>(_raw(row,url).first).image!;
  final boundary=tester.renderObject<RenderRepaintBoundary>(_row(row));
  final result=(await tester.runAsync(()async{
    final codec=await ui.instantiateImageCodec(file.encoded,targetWidth:width,allowUpscaling:false);final expected=(await codec.getNextFrame()).image;
    try{
      final actualBytes=await _rgba(raw),stockBytes=await _rgba(expected);
      final painted=await boundary.toImage(pixelRatio:1);
      try{return(same:listEquals(actualBytes,stockBytes),dimensions:(expected.width,expected.height),rgba:sha256.convert(actualBytes).toString(),paint:sha256.convert(await _rgba(painted)).toString());}finally{painted.dispose();}
    }finally{expected.dispose();codec.dispose();}
  }))!;
  expect((raw.width,raw.height),result.dimensions);expect(result.same,isTrue,reason:'exact stock decode RGBA');
  debugPrintSynchronously('CONTINUE_DISK_COPY $tag row=$row url=$url budget=$width reads=${file.reads} bytes=${file.bytes} rgba=${result.rgba} paint=${result.paint}');
  return result.rgba;
}
void main(){
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;late PathProviderPlatform savedPaths;late BaseCacheManager savedCache;
  setUpAll(()async{
    root=await Directory.systemTemp.createTemp('continue-artwork-copy-');
    savedPaths=PathProviderPlatform.instance;PathProviderPlatform.instance=_Paths(root.path);
    savedCache=CachedNetworkImageProvider.defaultCacheManager;
    try{await savedCache.getFileFromCache('continue-copy-initialize');}catch(_){}
  });
  tearDownAll(()async{CachedNetworkImageProvider.defaultCacheManager=savedCache;PathProviderPlatform.instance=savedPaths;await root.delete(recursive:true);});
  for(final platform in [TargetPlatform.android,TargetPlatform.iOS,TargetPlatform.windows]){
    final native=!_stock&&platform!=TargetPlatform.windows;
    testWidgets('Continue Watching actual encoded-file parity ($platform)',(tester)async{
      final folder=root.createTempSync('${platform.name}-');
      final cache=_ResumeFiles();
      final first=cache.files[_still]=_write(folder,'first.jpg',_jpeg(21));
      final refreshed=_write(folder,'refresh.jpg',_jpeg(22,height:600));
      final banner=cache.files[_banner]=_write(folder,'banner.jpg',_jpeg(23));
      final poster=cache.files[_poster]=_write(folder,'poster.jpg',_jpeg(24));
      final live=cache.files[_live]=_write(folder,'live.jpg',_jpeg(25));
      final replacement=cache.files[_replacement]=_write(folder,'replacement.jpg',_jpeg(26));
      final bad=cache.files[_bad]=_write(folder,'bad.jpg',Uint8List.fromList([1,2,3,4]));
      final start=Completer<void>(),refresh=Completer<void>(),newArt=Completer<void>();
      addTearDown((){for(final gate in [start,refresh,newArt]){if(!gate.isCompleted)gate.complete();}});
      cache.scripts[_still]=(progress)async*{
        if(cache.count(_still)>1){yield FileInfo(cache.files[_still]!,FileSource.Cache,DateTime(2099),_still);return;}
        await start.future;
        yield FileInfo(first,FileSource.Cache,DateTime(2000),_still);
        await refresh.future;
        if(progress)yield DownloadProgress(_still,refreshed.encoded.length,128);
        cache.files[_still]=refreshed;
        yield FileInfo(refreshed,FileSource.Online,DateTime(2099),_still,statusCode:200);
      };
      cache.scripts[_replacement]=(_)async*{await newArt.future;yield FileInfo(replacement,FileSource.Online,DateTime(2099),_replacement);};
      CachedNetworkImageProvider.defaultCacheManager=cache;
      final oldQuality=highQualityArtwork.value;highQualityArtwork.value=false;
      tester.view.physicalSize=const Size(1300,920);tester.view.devicePixelRatio=1;
      imageCache..clear()..clearLiveImages();
      addTearDown((){CachedNetworkImageProvider.defaultCacheManager=savedCache;highQualityArtwork.value=oldQuality;imageCache..clear()..clearLiveImages();tester.view.reset();});
      final items=[for(var i=0;i<6;i++)MultimediaItem(title:'اختبار المتابعة $i',url:'https://resume-copy-title.invalid/$i',contentType:i==4?MultimediaContentType.livestream:MultimediaContentType.anime,bannerUrl:switch(i){1=>_banner,2=>_bad,4=>_live,5=>null,_=>'$_origin/unused-banner-$i.jpg'},posterUrl:switch(i){2=>_poster,5=>'',_=>'$_origin/unused-poster-$i.jpg'})];
      var position=12,replaced=false,full=false;
      late StateSetter update;
      Future<void> mount()=>tester.pumpWidget(ProviderScope(child:MaterialApp(locale:const Locale('ar'),localizationsDelegates:AppLocalizations.localizationsDelegates,supportedLocales:AppLocalizations.supportedLocales,home:Scaffold(body:SingleChildScrollView(child:StatefulBuilder(builder:(_,set){update=set;return Wrap(spacing:12,runSpacing:12,children:[for(var i=0;i<(full?1:6);i++)RepaintBoundary(key:ValueKey('resume-copy-$i'),child:SizedBox(width:full?320:260,height:150,child:ContinueWatchingCard(width:full?320:260,historyItem:HistoryItem(item:items[i],position:position,duration:100,episode:7,timestamp:position,episodePosterUrl:switch(i){0=>replaced?_replacement:_still,1=>_unavailable,2=>null,3=>_still,4=>_unavailable,_=>null}))))]);}))))));
      await mount();
      await _wait(tester,()=>cache.count(_still)==1&&_leaf(0,_still).evaluate().isNotEmpty);
      final firstLeaf=tester.widget<OctoImage>(_leaf(0,_still));
      expect(_width(firstLeaf),260);
      final stockImage=ResizeImage.resizeIfNeeded(260,null,const CachedNetworkImageProvider(_still));
      final other=stockImage.resolve(ImageConfiguration.empty);
      expect(other.completer,same(firstLeaf.image.resolve(ImageConfiguration.empty).completer));
      final chunks=<int>[];
      final listener=ImageStreamListener((info,_)=>info.dispose(),onChunk:(event)=>chunks.add(event.cumulativeBytesLoaded));
      other.addListener(listener);
      final visible=<int,(String,_MeasuredFile)>{0:(_still,first),1:(_banner,banner),2:(_poster,poster),3:(_still,first),4:(_live,live)};
      final tag=platform.name;
      Future<void> verifyAll(String phase)async{
        for(final entry in visible.entries){final(url,file)=entry.value;await _verify(tester,row:entry.key,url:url,file:file,logicalWidth:260,native:native,tag:'$tag $phase');}
      }
      try{
        start.complete();
        await verifyAll('cold');
        expect(tester.widget<RawImage>(_raw(0,_still)).image!.isCloneOf(tester.widget<RawImage>(_raw(3,_still)).image!),isTrue);
        expect(cache.requested.map((r)=>r.url),unorderedEquals([_still,_unavailable,_bad,_banner,_poster,_live]));
        for(final file in [first,banner,poster,live,bad]){expect(file.reads,native?0:1);expect(file.bytes,native?0:file.encoded.length);}
        expect(find.descendant(of:_row(5),matching:find.byType(OctoImage)),findsNothing);
        final recorded=cache.requested.toList();
        final leaves=[for(final entry in visible.entries) tester.widget<OctoImage>(_leaf(entry.key,entry.value.$1))];
        update(()=>position=76);await tester.pumpAndSettle();
        expect(cache.requested,recorded);
        expect([for(final e in visible.entries)tester.widget<OctoImage>(_leaf(e.key,e.value.$1))],orderedEquals(leaves),reason:'progress never rebuilds actual art leaf');
        expect(tester.widgetList<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).map((w)=>w.value),List.filled(5,.76));
        final old= tester.widget<RawImage>(_raw(0,_still)).image!.clone();
        try{
          refresh.complete();
          await _wait(tester,()=>_raw(0,_still).evaluate().isNotEmpty&&_raw(3,_still).evaluate().isNotEmpty&&!tester.widget<RawImage>(_raw(0,_still)).image!.isCloneOf(old)&&!tester.widget<RawImage>(_raw(3,_still)).image!.isCloneOf(old));
          visible[0]=(_still,refreshed);visible[3]=(_still,refreshed);
          await verifyAll('200');
        }finally{old.dispose();}
        expect(chunks,[128]);expect(cache.count(_still),1);expect(cache.delivered[_still],2);expect(refreshed.reads,native?0:1);expect(refreshed.bytes,native?0:refreshed.encoded.length);
      }finally{other.removeListener(listener);}
      update(()=>replaced=true);await tester.pump();
      await _wait(tester,()=>cache.count(_replacement)==1);
      expect(find.descendant(of:_row(0),matching:find.byWidgetPredicate((w)=>w is RawImage&&w.image!=null)),findsNothing);
      expect(_raw(3,_still),findsOneWidget);
      newArt.complete();
      visible[0]=(_replacement,replacement);
      await verifyAll('replacement');
      expect(replacement.reads,native?0:1);expect(replacement.bytes,native?0:replacement.encoded.length);
      highQualityArtwork.value=true;await tester.pump();
      final hqWidth=artworkDisplayDecodeWidth(paintedWidth:260,devicePixelRatio:1,highQuality:true,sizeHighQualityToDisplay:true)!;
      await _wait(tester,()=>visible.entries.every((e)=>_raw(e.key,e.value.$1).evaluate().isNotEmpty&&tester.widget<RawImage>(_raw(e.key,e.value.$1).first).image!.width==hqWidth));
      await verifyAll('quality');
      for(final file in [replacement,refreshed,banner,poster,live]){
        expect(file.reads,native?0:2);expect(file.bytes,native?0:file.encoded.length*2);
      }
      expect(cache.count(_still),2);expect(cache.count(_banner),2);expect(cache.count(_poster),2);expect(cache.count(_live),2);expect(cache.count(_replacement),2);
      final beforeRead=replacement.reads,beforeBytes=replacement.bytes;
      tester.view.devicePixelRatio=7;tester.view.physicalSize=const Size(2240,2100);
      update(()=>full=true);await tester.pump();
      await _wait(tester,()=>_raw(0,_replacement).evaluate().isNotEmpty&&tester.widget<RawImage>(_raw(0,_replacement).first).image!.width==960);
      expect(_width(tester.widget<OctoImage>(_leaf(0,_replacement))),isNull);
      await _verify(tester,row:0,url:_replacement,file:replacement,logicalWidth:320,native:native,tag:'$tag full');
      expect(replacement.reads-beforeRead,1);expect(replacement.bytes-beforeBytes,replacement.encoded.length);expect(cache.count(_replacement),3);
      expect(cache.requested.every((r)=>r.progress&&r.key==null&&r.headers==null),isTrue,reason:'default-cache request options, progress and authority unchanged');
      expect(cache.requested.map((r)=>r.url).toSet(),{_still,_unavailable,_bad,_banner,_poster,_live,_replacement});
      expect(tester.takeException(),isNull);
      await tester.pumpWidget(const SizedBox.shrink());await tester.pump();
    },variant:TargetPlatformVariant.only(platform),timeout:const Timeout(Duration(seconds:70)));
  }
}
