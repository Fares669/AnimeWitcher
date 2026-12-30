import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_desktop_hero.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const _stock = bool.fromEnvironment('STOCK_DETAILS_SCRIM');
const _banner='https://details-scrim.fixture.invalid/banner.png';
const _poster='https://details-scrim.fixture.invalid/poster.png';
const _frame=ValueKey<String>('details-scrim-real-hero');

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override Future<String?> getTemporaryPath() async => root;
  @override Future<String?> getApplicationSupportPath() async => root;
}
Future<Uint8List> _art(int width,int height) async {
  final recorder=ui.PictureRecorder();
  final canvas=ui.Canvas(recorder)..drawColor(const Color(0xff24588c),BlendMode.src);
  for(var y=0;y<7;y++) {
    for(var x=0;x<11;x++) {
      canvas.drawRect(Rect.fromLTWH(x*width/11,y*height/7,width/11,height/7),Paint()..color=Color.fromARGB(255,(x*53+y*7)%256,(y*41+x*13)%256,(x*19+y*29)%256));
    }
  }
  final picture=recorder.endRecording();
  final image=picture.toImageSync(width,height);
  picture.dispose();
  try {return Uint8List.sublistView((await image.toByteData(format:ui.ImageByteFormat.png))!);}
  finally {image.dispose();}
}
Finder _scrim(bool vertical) => find.descendant(of:find.byType(DetailsDesktopHero),matching:find.byWidgetPredicate((widget){
  if(widget is! DecoratedBox || widget.decoration is! BoxDecoration) return false;
  final gradient=(widget.decoration as BoxDecoration).gradient;
  if(gradient is! LinearGradient) return false;
  return vertical
      ? gradient.begin==Alignment.topCenter&&gradient.end==Alignment.bottomCenter&&gradient.colors.length==4&&gradient.colors[0]==Colors.transparent&&gradient.colors[1]==Colors.transparent
      : gradient.begin==AlignmentDirectional.centerStart&&gradient.end==AlignmentDirectional.centerEnd&&gradient.stops?.last==.72;
}));
Finder _image(String url)=>find.byElementPredicate((e){
  final raw=e.widget;
  return raw is RawImage&&raw.image!=null&&e.findAncestorWidgetOfExactType<FallbackPosterImage>()?.imageUrl==url;
});
({Rect rect, Paint paint}) _submitted(BoxDecoration decoration,Offset offset,ImageConfiguration configuration) {
  final painter=decoration.createBoxPainter();
  try {
    final canvas=TestRecordingCanvas();
    painter.paint(canvas,offset,configuration);
    final draws=canvas.invocations.map((r)=>r.invocation).where((i)=>i.memberName==#drawRect).toList();
    expect(draws,hasLength(1));
    expect(canvas.invocations.where((r)=>r.invocation.memberName==#saveLayer),isEmpty);
    return (rect:draws.single.positionalArguments[0] as Rect,paint:draws.single.positionalArguments[1] as Paint);
  } finally {painter.dispose();}
}
Future<Uint8List> _rgba(ui.Image image) async=>Uint8List.sublistView((await image.toByteData(format:ui.ImageByteFormat.rawRgba))!);
String _digest(Uint8List bytes)=>sha256.convert(bytes).toString();
void main(){
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform oldPaths;
  setUpAll(() async {
    directory=await Directory.systemTemp.createTemp('aw-details-scrim-');
    oldPaths=PathProviderPlatform.instance;
    PathProviderPlatform.instance=_Paths(directory.path);
    await posterCacheManager.config.repo.open();
    await posterCacheManager.config.repo.close();
    await posterCacheManager.config.fileSystem.createFile('initialization');
    await posterCacheManager.putFile(_banner,await _art(960,540),fileExtension:'png');
    await posterCacheManager.putFile(_poster,await _art(480,720),fileExtension:'png');
  });
  tearDownAll(() async {
    await posterCacheManager.dispose();
    PathProviderPlatform.instance=oldPaths;
    await directory.delete(recursive:true);
  });
  for(final (name,platform,physical,dpr,compact,direction,brightness) in const [
    ('phone-rtl-dark',TargetPlatform.iOS,Size(983,2129),2.5,true,TextDirection.rtl,Brightness.dark),
    ('phone-ltr-light',TargetPlatform.android,Size(540,1165),1.25,true,TextDirection.ltr,Brightness.light),
    ('wide-ltr-dark',TargetPlatform.windows,Size(1601,1127),1.25,false,TextDirection.ltr,Brightness.dark),
    ('wide-rtl-light',TargetPlatform.android,Size(1280,720),1.0,false,TextDirection.rtl,Brightness.light),
  ]) {
    testWidgets('real $name scrim submits less transparent area with exact hero pixels', (tester) async {
      tester.view.physicalSize=physical;
      tester.view.devicePixelRatio=dpr;
      final cache=PaintingBinding.instance.imageCache;
      cache..clear()..clearLiveImages();
      final oldQuality=highQualityArtwork.value;
      final oldFallback=artworkFallbackEnabled.value;
      final oldHost=malArtworkUnreachable.value;
      highQualityArtwork.value=false;
      artworkFallbackEnabled.value=false;
      malArtworkUnreachable.value=false;
      addTearDown(() {
        tester.view.reset();
        highQualityArtwork.value=oldQuality;
        artworkFallbackEnabled.value=oldFallback;
        malArtworkUnreachable.value=oldHost;
        cache..clear()..clearLiveImages();
      });
      final theme=ThemeData(brightness:brightness);
      final pose=ValueNotifier<(double,Offset)>((1,Offset.zero));
      addTearDown(pose.dispose);
      final item=MultimediaItem(title:'Hero scrim fixture',url:'https://details-scrim.fixture.invalid/title',posterUrl:_poster,bannerUrl:_banner,contentType:MultimediaContentType.anime,status:ShowStatus.ongoing,year:2025,score:8.4);
      await tester.pumpWidget(ProviderScope(child:MaterialApp(theme:theme,locale:Locale(direction==TextDirection.rtl?'ar':'en'),localizationsDelegates:AppLocalizations.localizationsDelegates,supportedLocales:AppLocalizations.supportedLocales,home:Scaffold(body:RepaintBoundary(key:_frame,child:ColoredBox(color:theme.scaffoldBackgroundColor,child:ValueListenableBuilder<(double,Offset)>(valueListenable:pose,child:DetailsDesktopHero(displayItem:item,details:item,detailsState:AsyncData<MultimediaItem?>(item),isMovie:false,itemUrl:item.url,onRefresh:()async{},showPoster:true,compact:compact,heroActions:FilledButton(onPressed:(){},child:const Text('Action')),child:const SizedBox(height:500)),builder:(_,geometry,hero)=>Transform.translate(offset:geometry.$2,child:Transform.scale(scale:geometry.$1,alignment:Alignment.topLeft,child:hero)))))))));
      for(var attempt=0;attempt<120&&(_image(_banner).evaluate().isEmpty||_image(_poster).evaluate().isEmpty);attempt++) {
        await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:8)));
        await tester.pump(const Duration(milliseconds:30));
      }
      await tester.pump(const Duration(seconds:1));
      await tester.pumpAndSettle();
      expect(_image(_banner),findsOneWidget);
      expect(_image(_poster),findsOneWidget);
      final art=tester.widget<RawImage>(_image(_banner)).image!.clone();
      addTearDown(art.dispose);
      final scrims=[_scrim(true),_scrim(false)];
      for(final finder in scrims){expect(finder,findsOneWidget);}
      final decorations=[for(final finder in scrims) tester.widget<DecoratedBox>(finder).decoration as BoxDecoration];
      final size=tester.getSize(scrims[0]);
      expect(tester.getSize(scrims[1]),size);
      final complete=Offset.zero&size;
      final shifted=const Offset(4.25,5.75)&size;
      final config=ImageConfiguration(size:size,devicePixelRatio:dpr,textDirection:direction);
      var covered=0.0;
      final pad=math.max(4.0,4/dpr);
      for(var i=0;i<2;i++) {
        final actual=_submitted(decorations[i],shifted.topLeft,config);
        final reference=_submitted(BoxDecoration(gradient:decorations[i].gradient),shifted.topLeft,config);
        expect(reference.rect,shifted);
        final expected=i==0?Rect.fromLTRB(shifted.left,math.max(shifted.top,shifted.top+size.height*(compact ? .5 : .34)-pad),shifted.right,shifted.bottom):direction==TextDirection.ltr?Rect.fromLTRB(shifted.left,shifted.top,math.min(shifted.right,shifted.left+size.width*.72+pad),shifted.bottom):Rect.fromLTRB(math.max(shifted.left,shifted.right-size.width*.72-pad),shifted.top,shifted.right,shifted.bottom);
        expect(actual.rect,_stock?shifted:expected);
        expect(actual.paint.blendMode,reference.paint.blendMode);
        expect(actual.paint.isAntiAlias,reference.paint.isAntiAlias);
        expect(actual.paint.style,reference.paint.style);
        covered+=actual.rect.width*actual.rect.height;
        final render=tester.renderObject<RenderDecoratedBox>(scrims[i]);
        expect(render.needsCompositing,isFalse);
      }
      final full=2*complete.width*complete.height;
      if (_stock) { expect(covered,full); } else { expect(covered,lessThan(full*.79)); }
      debugPrint('DETAILS_SCRIM_AREA $name full=${(full*dpr*dpr).round()} submitted=${(covered*dpr*dpr).round()} logicalFull=${full.toStringAsFixed(2)} logicalSubmitted=${covered.toStringAsFixed(2)}');

      Future<Uint8List> directRaster(bool reference,double scale) async {
        final recorder=ui.PictureRecorder();
        final canvas=ui.Canvas(recorder)..scale(dpr*scale);
        canvas.drawColor(const Color(0xff3b283f),BlendMode.src);
        canvas.drawImageRect(art,Rect.fromLTWH(0,0,art.width.toDouble(),art.height.toDouble()),shifted,Paint()..filterQuality=FilterQuality.medium);
        for(final actual in decorations){
          final painter=(reference?BoxDecoration(gradient:actual.gradient):actual).createBoxPainter();
          try{painter.paint(canvas,shifted.topLeft,config);}finally{painter.dispose();}
        }
        final picture=recorder.endRecording();
        final image=await picture.toImage(((shifted.right+13)*dpr*scale).ceil(),((shifted.bottom+13)*dpr*scale).ceil());
        picture.dispose();
        try{return await _rgba(image);}finally{image.dispose();}
      }
      for(final scale in [1.0,.25]) {
        final result=(await tester.runAsync(() async {
          final candidate=await directRaster(false,scale);
          final stock=await directRaster(true,scale);
          return (same:listEquals(candidate,stock),hash:_digest(candidate),stock:_digest(stock));
        }))!;
        expect(result.same,isTrue,reason:'$name scale=$scale candidate=${result.hash} stock=${result.stock}');
        debugPrint('DETAILS_SCRIM_DIRECT $name scale=$scale rgba=${result.hash}');
      }
      Future<Uint8List> frameBytes() async {
        final boundary=tester.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
        return (await tester.runAsync(() async {
          final image=await boundary.toImage(pixelRatio:dpr);
          try{return await _rgba(image);}finally{image.dispose();}
        }))!;
      }
      Future<void> compareMounted(String phase) async {
        final boxes=[for(final finder in scrims) tester.renderObject<RenderDecoratedBox>(finder)];
        final saved=[for(final box in boxes) box.decoration as BoxDecoration];
        final original=await frameBytes();
        final layers=tester.layers.map((layer)=>layer.runtimeType).toList();
        try {
          for(var i=0;i<boxes.length;i++){boxes[i].decoration=BoxDecoration(gradient:saved[i].gradient);}
          await tester.pump();
          for(final box in boxes){expect(box.decoration.runtimeType,BoxDecoration);}
          final stock=await frameBytes();
          expect(listEquals(original,stock),isTrue,reason:'$name $phase ${_digest(original)} vs ${_digest(stock)}');
          expect(tester.layers.map((layer)=>layer.runtimeType).toList(),layers);
          debugPrint('DETAILS_SCRIM_FRAME $name $phase rgba=${_digest(original)} layers=${layers.length}');
        } finally {
          for(var i=0;i<boxes.length;i++){boxes[i].decoration=saved[i];}
          await tester.pump();
        }
      }
      await compareMounted('rest');
      pose.value=(.28,const Offset(17.25,12.75));
      await tester.pumpAndSettle();
      await compareMounted('scaled');
      pose.value=(1,Offset.zero);
      await tester.pumpAndSettle();
      await compareMounted('returned');
      expect(tester.takeException(),isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },variant:TargetPlatformVariant.only(platform), timeout: const Timeout(Duration(seconds: 60)));
  }
}
