import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/core/utils/catalog_label.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:animewitcher/shared/widgets/poster_plate.dart';
import 'package:animewitcher/shared/widgets/thumbnail_error_placeholder.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const _stock = bool.fromEnvironment('STOCK_CATALOG_ARTWORK');
String _url(int index) => 'https://catalog-art.fixture.invalid/$index.png';
Color _color(int index) => Color(0xff000000 | ((index + 1) * 0x16231b & 0xffffff));
int _rgbaColor(int index) => ((_color(index).toARGB32() & 0xffffff) << 8) | 255;

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override Future<String?> getTemporaryPath() async => root;
  @override Future<String?> getApplicationSupportPath() async => root;
}

class _KnownArtwork implements ArtworkFallbackService {
  final ids = <int>[];
  @override String? cachedAnimeResolution(int malId, {required bool preferBanner}) {
    ids.add(malId);
    return switch(malId) {700001 => _url(6), 700002 => _url(7), _ => ''};
  }
  @override String? cachedTitleResolution(String title) => '';
  @override dynamic noSuchMethod(Invocation invocation) => throw StateError('Unexpected external fixture lookup: ${invocation.memberName}');
}
Future<Uint8List> _png(int index) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
    ..drawColor(_color(index),BlendMode.src)
    ..drawRect(const Rect.fromLTWH(100,180,440,600),Paint()..color=const Color(0xffa637db));
  final picture = recorder.endRecording();
  final image=picture.toImageSync(640,960);
  picture.dispose();
  try {return Uint8List.sublistView((await image.toByteData(format:ui.ImageByteFormat.png))!);}
  finally {image.dispose();}
}
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform oldPaths;
  setUpAll(() async {
    directory=await Directory.systemTemp.createTemp('aw-catalog-card-art-');
    oldPaths=PathProviderPlatform.instance;
    PathProviderPlatform.instance=_Paths(directory.path);
    await posterCacheManager.config.repo.open();
    await posterCacheManager.config.repo.close();
    await posterCacheManager.config.fileSystem.createFile('initialization');
    for(var i=0;i<9;i++) {await posterCacheManager.putFile(_url(i),await _png(i),fileExtension:'png');}
  });
  tearDownAll(() async {
    await posterCacheManager.dispose();
    PathProviderPlatform.instance=oldPaths;
    await directory.delete(recursive:true);
  });
  testWidgets('catalog timer and chrome updates preserve actual mounted artwork; changed inputs still rebind', (tester) async {
    final cache = PaintingBinding.instance.imageCache;
    cache..clear()..clearLiveImages();
    final oldQuality=highQualityArtwork.value;
    final oldFallback=artworkFallbackEnabled.value;
    final oldHost=malArtworkUnreachable.value;
    final oldLowRam=artworkUsesLowRamAndroid;
    final originalPlatform=debugDefaultTargetPlatformOverride;
    highQualityArtwork.value=false;
    artworkFallbackEnabled.value=true;
    malArtworkUnreachable.value=false;
    configureArtworkMemoryClass(lowRamAndroid:false);
    var viewport=const Size(430,930);
    tester.view.physicalSize=viewport;
    tester.view.devicePixelRatio=1;
    addTearDown(() {
      cache..clear()..clearLiveImages();
      highQualityArtwork.value=oldQuality; artworkFallbackEnabled.value=oldFallback; malArtworkUnreachable.value=oldHost;
      configureArtworkMemoryClass(lowRamAndroid:oldLowRam);
      // TargetPlatformVariant owns restoration of the global platform.
      tester.view.reset();
    });
    final service=_KnownArtwork();
    final now=tester.binding.clock.now;
    final expiry=now().add(const Duration(minutes:15,seconds:30));
    final schedule=NextAiring(episode:1,unixTime:expiry.millisecondsSinceEpoch~/1000);
    var revision=0;
    var firstMal=700001;
    var secondUrl=_url(1);
    var firstTitle='عنوان 0';
    var lookup='Lookup zero';
    var english='English zero';
    var hideThird=false;
    var shimmer=true;
    var theme=ThemeData.dark();
    var locale=const Locale('ar');
    late StateSetter update;
    final taps=<int>[];
    await tester.pumpWidget(ProviderScope(overrides:[artworkFallbackServiceProvider.overrideWithValue(service)], child:StatefulBuilder(builder:(context,setState){
      update=setState;
      final callbackRevision=revision;
      return MaterialApp(theme:theme,locale:locale,localizationsDelegates:AppLocalizations.localizationsDelegates,supportedLocales:AppLocalizations.supportedLocales,home:Scaffold(body:Builder(builder:(context){
        final width=MultimediaCardLayout.cardWidth(context,isPortrait:true);
        return Center(child:Wrap(spacing:8,runSpacing:8,children:[for(var i=0;i<6;i++) SizedBox(width:width,height:width*1.5+64,child:MultimediaCard.fromItem(key:ValueKey('catalog-art-$i'),item:MultimediaItem(title:i==0?firstTitle:'عنوان $i',url:'https://catalog-art.fixture.invalid/title/$i',provider:'fixture',posterUrl:i==1?secondUrl:i==2&&hideThird?'':_url(i),contentType:MultimediaContentType.anime,nextAiring:schedule,episodeBadge:revision.isOdd?'الحلقة 1':null,catalogEpisodeNumber:1,syncData:{'malId':'${i==0?firstMal:700010+i}','englishTitle':i==0?lookup:'Lookup $i','awEnglishTitle':i==0?english:'English $i','awMalScore':'${8+revision*.01}'}),heroTag:'catalog-art-hero-$i',timing:MultimediaCardTiming.broadcast,airingClock:now,selection:revision.isOdd?true:null,showImageLoadingShimmer:shimmer,onTap:()=>taps.add(callbackRevision))) ]));
      })));
    })));
    Finder card(int i)=>find.byKey(ValueKey('catalog-art-$i'));
    Finder leaf(int i)=>find.descendant(of:card(i),matching:find.byType(FallbackPosterImage));
    Finder raw(int i)=>find.descendant(of:card(i),matching:find.byWidgetPredicate((w)=>w is RawImage&&w.image!=null));
    FallbackPosterImage poster(int i)=>tester.widget<FallbackPosterImage>(leaf(i));
    ui.Image frame(int i)=>tester.widget<RawImage>(raw(i).first).image!;
    int artIndex(int i)=>i==0?(firstMal==700001?6:7):i==1&&secondUrl==_url(8)?8:i;
    List<int> shown()=>[for(var i=0;i<6;i++) if(i!=2||!hideThird)i];
    CachedNetworkImageProvider source(int i){
      final image=tester.widget<OctoImage>(find.descendant(of:leaf(i),matching:find.byType(OctoImage))).image;
      return (image is ResizeImage?image.imageProvider:image) as CachedNetworkImageProvider;
    }
    Future<void> waitForImages() async {
      final keys=<int,Object>{};
      final widths=<int,int>{};
      for(final i in shown()) {
        final budget=poster(i).memCacheWidth;
        widths[i]=budget==null||budget>640?640:budget;
        keys[i]=await ResizeImage.resizeIfNeeded(budget,null,CachedNetworkImageProvider(_url(artIndex(i)),cacheManager:posterCacheManager)).obtainKey(ImageConfiguration.empty);
      }
      bool ready()=>shown().every((i)=>raw(i).evaluate().isNotEmpty&&frame(i).width==widths[i]&&cache.statusForKey(keys[i]!).keepAlive);
      for(var attempt=0;attempt<120&&!ready();attempt++) {
        await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:8)));
        await tester.pump(const Duration(milliseconds:30));
      }
      await tester.pump(const Duration(milliseconds:250));
      await tester.pumpAndSettle();
      expect(ready(),isTrue);
      for(final i in shown()) {
        expect(source(i).url,_url(artIndex(i)));
        expect(source(i).cacheManager,same(posterCacheManager));
        expect(frame(i).height,closeTo(frame(i).width*1.5,1));
        final pixels=(await tester.runAsync(()=>frame(i).toByteData(format:ui.ImageByteFormat.rawRgba)))!;
        expect(pixels.getUint32(0),_rgbaColor(artIndex(i)));
      }
    }
    await waitForImages();
    expect(service.ids,contains(700001));
    final originalFrames=[for(var i=0;i<6;i++) frame(i).clone()];
    for(final image in originalFrames) {addTearDown(image.dispose);}
    final originalRects=[for(var i=0;i<6;i++) tester.getRect(raw(i).first)];
    final originalLeaves=[for(var i=0;i<6;i++) poster(i)];
    var totalLeafBuilds=0;
    final oldBuild=debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget=(element,builtOnce){if(element.widget is FallbackPosterImage) totalLeafBuilds++;};
    try {
      String label()=>tester.widget<Text>(find.descendant(of:card(0),matching:find.textContaining('بعد '))).data!;
      var lastLabel=label();
      for(var i=0;i<5;i++) {
        await tester.pump(const Duration(minutes:1));
        await tester.pumpAndSettle();
        expect(label(),isNot(lastLabel)); lastLabel=label();
        for(var j=0;j<6;j++) {
          expect(identical(poster(j),originalLeaves[j]),!_stock);
          expect(frame(j).isCloneOf(originalFrames[j]),isTrue);
          expect(tester.getRect(raw(j).first),originalRects[j]);
        }
      }
      final timerBuilds=totalLeafBuilds;
      expect(timerBuilds,_stock?30:0);
      for(var i=1;i<=5;i++) {
        update(()=>revision=i);
        await tester.pumpAndSettle();
        expect(find.text('الحلقة 1'),i.isOdd?findsNWidgets(6):findsNothing);
        expect(find.byIcon(Icons.check_rounded),i.isOdd?findsNWidgets(6):findsNothing);
        for(var j=0;j<6;j++) {
          expect(identical(poster(j),originalLeaves[j]),!_stock);
          expect(frame(j).isCloneOf(originalFrames[j]),isTrue);
          expect(tester.getRect(raw(j).first),originalRects[j]);
        }
      }
      final parentBuilds=totalLeafBuilds-timerBuilds;
      expect(parentBuilds,_stock?30:0);
      debugPrint('CATALOG_ARTWORK timer=$timerBuilds parent=$parentBuilds cards=6 sameBacking=true');
    } finally {debugOnRebuildDirtyWidget=oldBuild;}
    await tester.tap(find.descendant(of:card(0),matching:find.text(firstTitle)));
    expect(taps,[5]);
    // Same title/identity, different artwork URL. Do not retain the old frame.
    update(()=>secondUrl=_url(8));
    await tester.pump(); await waitForImages();
    expect(poster(1).imageUrl,_url(8));
    expect(frame(1).isCloneOf(originalFrames[1]),isFalse);
    expect(frame(0).isCloneOf(originalFrames[0]),isTrue);
    // Same primary URL, different MAL identity and its synchronous cached art.
    update(()=>firstMal=700002);
    await tester.pump(); await waitForImages();
    expect(poster(0).imageUrl,_url(0));
    expect(poster(0).malId,700002);
    expect(service.ids,contains(700002));
    expect(source(0).url,_url(7));
    expect(frame(0).isCloneOf(originalFrames[0]),isFalse);
    update(()=>lookup='Updated lookup');
    await tester.pump(); await waitForImages();
    expect(poster(0).title,'Updated lookup');
    update(()=>locale=const Locale('en'));
    await tester.pumpAndSettle();
    await waitForImages();
    expect(find.text(english),findsOneWidget);
    expect((poster(0).errorWidget(tester.element(leaf(0))) as ThumbnailErrorPlaceholder).label,english);
    update(()=>english='New English title');
    await tester.pumpAndSettle();
    expect(find.text(english),findsOneWidget);
    expect((poster(0).errorWidget(tester.element(leaf(0))) as ThumbnailErrorPlaceholder).label,english);
    update(()=>firstTitle='عنوان مختلف');
    await tester.pumpAndSettle();
    expect((poster(0).placeholder(tester.element(leaf(0))) as PosterPlate).seed,firstTitle);
    update(()=>shimmer=false);
    await tester.pumpAndSettle();
    expect(poster(0).placeholder(tester.element(leaf(0))),isA<DecoratedBox>());
    update(()=>theme=ThemeData.light());
    await tester.pumpAndSettle();
    final context=tester.element(leaf(0));
    final loading=poster(0).placeholder(context) as DecoratedBox;
    final gradient=(loading.decoration as BoxDecoration).gradient as LinearGradient;
    expect(gradient.colors,[Theme.of(context).colorScheme.surfaceContainerHighest,Theme.of(context).colorScheme.surface]);
    update(()=>hideThird=true);
    await tester.pumpAndSettle();
    expect(poster(2).imageUrl,isEmpty);
    expect(raw(2),findsNothing);
    final missing=tester.widget<ThumbnailErrorPlaceholder>(find.descendant(of:card(2),matching:find.byType(ThumbnailErrorPlaceholder)));
    expect(missing.label,'English 2');
    final oldWidth=poster(0).memCacheWidth;
    highQualityArtwork.value=true;
    await tester.pump(); await waitForImages();
    expect(poster(0).memCacheWidth,greaterThan(oldWidth!));
    expect(poster(0).memCacheWidth,artworkDisplayDecodeWidth(paintedWidth:MultimediaCardLayout.cardWidth(tester.element(card(0)),isPortrait:true),devicePixelRatio:1,highQuality:true,sizeHighQualityToDisplay:true));
    tester.view.physicalSize=viewport*2;
    tester.view.devicePixelRatio=2;
    await tester.pump(); await waitForImages();
    expect(poster(0).memCacheWidth,artworkDisplayDecodeWidth(paintedWidth:MultimediaCardLayout.cardWidth(tester.element(card(0)),isPortrait:true),devicePixelRatio:2,highQuality:true,sizeHighQualityToDisplay:true));
    tester.platformDispatcher.textScaleFactorTestValue=2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    await waitForImages();
    expect(find.text(english),findsOneWidget);
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    await tester.pumpAndSettle();
    if(originalPlatform==TargetPlatform.android) {
      final before=frame(0).clone();
      addTearDown(before.dispose);
      configureArtworkMemoryClass(lowRamAndroid:true);
      update((){});
      await tester.pump(); await waitForImages();
      expect(poster(0).queueStaticPosterDecode,isTrue);
      expect(source(0),isA<QueuedPosterImageProvider>());
      expect(frame(0).isCloneOf(before),isTrue);
      configureArtworkMemoryClass(lowRamAndroid:false);
      // The desktop standard-quality route uses queued providers.
      debugDefaultTargetPlatformOverride=TargetPlatform.windows;
      viewport=const Size(1280,900);
      tester.view.physicalSize=viewport*2;
      highQualityArtwork.value=false;
      update((){});
      await tester.pump(); await waitForImages();
      expect(poster(0).queueStaticPosterDecode,isTrue);
      expect(source(0),isA<QueuedPosterImageProvider>());
      expect(poster(0).memCacheWidth,artworkDisplayDecodeWidth(paintedWidth:MultimediaCardLayout.cardWidth(tester.element(card(0)),isPortrait:true),devicePixelRatio:2,highQuality:false));
    }
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride=originalPlatform;
  },variant:TargetPlatformVariant(<TargetPlatform>{TargetPlatform.android,TargetPlatform.iOS}), timeout: const Timeout(Duration(seconds: 90)));
}
