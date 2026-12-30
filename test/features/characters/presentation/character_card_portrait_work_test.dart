import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/characters/presentation/character_card.dart';
import 'package:animewitcher/features/characters/presentation/character_portrait_image.dart';
import 'package:animewitcher/features/characters/presentation/characters_screen.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_popular_characters_section.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/cards_wrapper.dart';
import 'package:animewitcher/shared/widgets/thumbnail_error_placeholder.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:file/file.dart' as fs;
import 'package:file/local.dart';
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
import '../../../support/memory_storage_service.dart';
import '../../../support/test_fonts.dart';
const _stock=bool.fromEnvironment('STOCK_CHARACTER_CARD_MEMO');
const _root=ValueKey('character-card-work-frame');
const _sourceW=640,_sourceH=960;
const _origin='https://char-card-art.fixture.invalid';
String _url(int i)=>'$_origin/$i.jpg';
const _bad='$_origin/bad.jpg';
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
  debugPrintSynchronously('CHAR_CARD_ART_READY $stage ready=${ready()} polls=$polls ${witness?.call() ?? ''}');
  expect(ready(), isTrue, reason: stage);
}
class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override Future<String?> getTemporaryPath() async => root;
  @override Future<String?> getApplicationSupportPath() async => root;
}
class _LocalPhotos implements cache.BaseCacheManager {
  _LocalPhotos(this.files);final Map<String,fs.File> files;final requests=<(String,bool)>[];
  @override Stream<cache.FileResponse> getFileStream(String url,{String? key,Map<String,String>? headers,bool withProgress=false}) async* {
    requests.add((url,withProgress));expect(key,isNull);expect(headers,isNull);final file=files[url];if(file==null) throw StateError('Offline fixture missing $url');yield cache.FileInfo(file,cache.FileSource.Cache,DateTime.utc(2099),url);
  }
  @override dynamic noSuchMethod(Invocation i)=>super.noSuchMethod(i);
}
AnimeWitcherCharacterHit _hit(int i,{int revision=0,String? url,String? name})=>AnimeWitcherCharacterHit(id:'$i',name:name??'شخصية $i',imageUrl:url??_url(i%6),likes:1+100*revision+i);
class _Catalogue extends AnimeWitcherNativeProvider {
  _Catalogue(StorageService storage):super(Dio()..interceptors.add(InterceptorsWrapper(onRequest:(opt,_)=>throw StateError('Unexpected HTTP ${opt.uri}'))),SettingsRepository(storage));
  final pages=<int>[];final requests=<Completer<AnimeWitcherCharacterPage>>[];
  @override Future<AnimeWitcherCharacterPage> getCharactersPage({int page=0,int hitsPerPage=animeWitcherCharacterBrowseHitsPerPage}) {pages.add(page);final gate=Completer<AnimeWitcherCharacterPage>();requests.add(gate);return gate.future;}
}
AnimeWitcherCharacterPage _page(int page,{required bool more})=>AnimeWitcherCharacterPage(items:[for(var i=0;i<24;i++) _hit(page*24+i)],page:page,hasMore:more);
Finder _card(int id,{bool skipOffstage=false})=>find.byWidgetPredicate((w)=>w is CharacterPosterCard&&w.character.id=='$id',skipOffstage:skipOffstage);
Finder _portrait(int id)=>find.descendant(of:_card(id),matching:find.byType(CharacterPortraitImage,skipOffstage:false),skipOffstage:false);
Finder _octo(int id)=>find.descendant(of:_portrait(id),matching:find.byType(OctoImage,skipOffstage:false),skipOffstage:false);
Finder _raw(int id)=>find.descendant(of:_portrait(id),matching:find.byWidgetPredicate((w)=>w is RawImage&&w.image!=null,skipOffstage:false),skipOffstage:false);
List<int> _mounted({bool visible=false})=>find.byType(CharacterPosterCard,skipOffstage:visible).evaluate().map((e)=>int.parse((e.widget as CharacterPosterCard).character.id)).toList()..sort();
typedef _Shot=({Element card,Element portrait,Element octo,CharacterPortraitImage config,ImageProvider<Object> provider,Object key,ui.Image image,Rect rect,String hash});
Future<String> _hash(WidgetTester t,ui.Image frame) async=>(await t.runAsync(() async=>sha256.convert(await _rgba(frame)).toString()))!;
Future<_Shot> _shot(WidgetTester t,int id) async {
  final image=t.widget<RawImage>(_raw(id)).image!,provider=t.widget<OctoImage>(_octo(id)).image;
  return(card:t.element(_card(id)),portrait:t.element(_portrait(id)),octo:t.element(_octo(id)),config:t.widget<CharacterPortraitImage>(_portrait(id)),provider:provider,key:await provider.obtainKey(ImageConfiguration.empty),image:image.clone(),rect:t.getRect(_raw(id)),hash:await _hash(t,image));
}
Future<void> _waitImages(WidgetTester t,List<int> ids,String stage) async {
  await _wait(t,()=>ids.every((i)=>_raw(i).evaluate().length==1),stage);await t.pump(const Duration(milliseconds:1100));await t.pumpAndSettle();
}
Future<void> _verifyReference(WidgetTester t,int id,Uint8List encoded,{required String tag}) async {
  final portrait=t.widget<CharacterPortraitImage>(_portrait(id)),leaf=t.widget<OctoImage>(_octo(id)),raw=t.widget<RawImage>(_raw(id)).image!;
  expect(leaf.fit,BoxFit.cover);expect(leaf.filterQuality,FilterQuality.medium);expect(leaf.fadeInDuration,const Duration(milliseconds:500));expect(leaf.fadeOutDuration,const Duration(milliseconds:1000));
  final provider=leaf.image;final ui.TargetImageSizeCallback? target;
  final int? standardWidth;
  if(provider is ResizeImage){target=null;standardWidth=provider.width;expect((provider.imageProvider as CachedNetworkImageProvider).url,portrait.url);}
  else if(provider is CachedNetworkImageProvider){target=null;standardWidth=null;expect(provider.url,portrait.url);}
  else {final dynamic cover=provider;final int w=cover.width as int,h=cover.height as int;expect((cover.source as CachedNetworkImageProvider).url,portrait.url);standardWidth=null;target=(int iw,int ih){if(w>=iw||h>=ih) return const ui.TargetImageSize();final wr=w*ih,hr=h*iw;return wr>=hr?ui.TargetImageSize(width:w,height:(wr+iw-1)~/iw):ui.TargetImageSize(width:(hr+ih-1)~/ih,height:h);};}
  final result=(await t.runAsync(() async {final codec=target==null?await ui.instantiateImageCodec(encoded,targetWidth:standardWidth,allowUpscaling:false):await ui.instantiateImageCodecWithSize(await ui.ImmutableBuffer.fromUint8List(encoded),getTargetSize:target);final expected=(await codec.getNextFrame()).image;try {final rgba=await _rgba(raw);return(same:listEquals(rgba,await _rgba(expected)),width:expected.width,height:expected.height,hash:sha256.convert(rgba).toString());} finally {expected.dispose();codec.dispose();}}))!;
  expect(result.same,isTrue);expect((raw.width,raw.height),(result.width,result.height));debugPrintSynchronously('CHAR_CARD_ART_RAW $tag id=$id url=${portrait.url} ${raw.width}x${raw.height} ${result.hash}');
}
void main(){
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;late cache.BaseCacheManager priorManager;
  late PathProviderPlatform originalPaths;
  final art=<String,Uint8List>{};final files=<String,fs.File>{};
  setUpAll(() async {
    directory=await Directory.systemTemp.createTemp('aw-char-card-work-');
    originalPaths=PathProviderPlatform.instance;
    PathProviderPlatform.instance=_Paths(directory.path);
    priorManager=CachedNetworkImageProvider.defaultCacheManager;
    if(priorManager is cache.CacheManager){
      final manager=priorManager as cache.CacheManager;
      await manager.config.repo.open();
      await manager.config.fileSystem.createFile('prep');
    }
    final fonts=FontLoader(AppTheme.appFontFamily);for(final weight in ['Regular','Medium','SemiBold','Bold']){fonts.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));}await fonts.load();await TestFonts.loadFamily('MaterialIcons',[TestFonts.materialFont('MaterialIcons-Regular.otf')]);
    for(var i=0;i<7;i++){art[_url(i)]=_photo(400+i);}art[_bad]=Uint8List.fromList([1,2,3,4]);
    var serial=0;for(final entry in art.entries){final file=const LocalFileSystem().file('${directory.path}/${serial++}.jpg');await file.writeAsBytes(entry.value);files[entry.key]=file;}
  });
  tearDownAll(() async {
    CachedNetworkImageProvider.defaultCacheManager=priorManager;
    try {
      if(priorManager is cache.CacheManager) await priorManager.dispose();
    } finally {
      PathProviderPlatform.instance=originalPaths;
      await directory.delete(recursive:true);
    }
  });
  for(final platform in const [TargetPlatform.android,TargetPlatform.iOS,TargetPlatform.windows]) {
    testWidgets('Home popular portrait work across fresh catalog snapshots ($platform)',(t) async {
      final tag=platform.name;final manager=_LocalPhotos(files);CachedNetworkImageProvider.defaultCacheManager=manager;
      final oldQuality=highQualityArtwork.value;highQualityArtwork.value=false;imageCache..clear()..clearLiveImages();
      final logical=platform==TargetPlatform.windows?const Size(1000,700):const Size(390,844);
      t.view.physicalSize=logical*2;t.view.devicePixelRatio=2;
      final state=ValueNotifier<List<AnimeWitcherCharacterHit>>([for(var i=0;i<12;i++) _hit(i)]);
      final settings=ValueNotifier<({ThemeData theme,Locale locale})>((theme:AppTheme.createPaletteTheme(AppTheme.oceanPalette),locale:const Locale('ar')));
      final shots=<int,_Shot>{};
      Future<void> paint(String phase) async=>debugPrintSynchronously('CHAR_CARD_ART_FRAME $tag $phase ${await _paint(t)}');
      try {
        await t.pumpWidget(ProviderScope(child:ValueListenableBuilder(valueListenable:settings,builder:(_,appearance,_)=>MaterialApp(theme:appearance.theme,locale:appearance.locale,localizationsDelegates:AppLocalizations.localizationsDelegates,supportedLocales:AppLocalizations.supportedLocales,debugShowCheckedModeBanner:false,
          home:Scaffold(body:RepaintBoundary(key:_root,child:Align(alignment:Alignment.topCenter,child:ValueListenableBuilder<List<AnimeWitcherCharacterHit>>(valueListenable:state,builder:(_,rows,_)=>HomePopularCharactersSection(title:'الشخصيات الأكثر شهرة',characters:rows))))),
        ))));
        await _waitImages(t,_mounted(),'$tag initial real rail photos');
        final firstFocus=t.widget<Focus>(find.descendant(of:find.descendant(of:_card(0),matching:find.byType(CardsWrapper)),matching:find.byType(Focus)).first).focusNode!;
        firstFocus.requestFocus();await t.pumpAndSettle();expect(FocusManager.instance.primaryFocus,same(firstFocus));
        final ids=_mounted();expect(ids.length,greaterThanOrEqualTo(3));expect(ids,containsAll(_mounted(visible:true)));if(platform!=TargetPlatform.windows) expect(ids.toSet().difference(_mounted(visible:true).toSet()),isNotEmpty);
        await _waitImages(t,ids,'$tag focused rail settled');
        final urls=<String>{};
        for(final i in ids){shots[i]=await _shot(t,i);expect(shots[i]!.image.width,320);expect(shots[i]!.image.height,480);if(urls.add(_url(i%6))) await _verifyReference(t,i,art[_url(i%6)]!,tag:'$tag initial');}
        final requests=manager.requests.toList();expect(requests.map((r)=>r.$1).toSet(),urls);expect(requests.length,urls.length);
        expect(requests.every((r)=>r.$2==(platform==TargetPlatform.windows)),isTrue);await paint('initial');
        final cardElements=shots.values.map((s)=>s.card).toSet(),portraitElements=shots.values.map((s)=>s.portrait).toSet(),octoElements=shots.values.map((s)=>s.octo).toSet();
        var cardBuilds=0,portraitBuilds=0,octoBuilds=0;final previous=debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget=(element,builtOnce){previous?.call(element,builtOnce);if(cardElements.contains(element)) cardBuilds++;if(portraitElements.contains(element)) portraitBuilds++;if(octoElements.contains(element)) octoBuilds++;};
        final frames=<String>[];
        try {
          for(var r=1;r<=6;r++){
            state.value=[for(var i=0;i<12;i++) _hit(i,revision:r)];await t.pumpAndSettle();expect(_mounted(),ids);expect(FocusManager.instance.primaryFocus,same(firstFocus));
            for(final i in ids){final old=shots[i]!;expect(t.element(_card(i)),same(old.card));expect(t.element(_portrait(i)),same(old.portrait));expect(t.element(_octo(i)),same(old.octo));expect(identical(t.widget<CharacterPortraitImage>(_portrait(i)),old.config),!_stock);
              final image=t.widget<OctoImage>(_octo(i)).image;expect(identical(image,old.provider),!_stock);expect(await image.obtainKey(ImageConfiguration.empty),old.key);final raw=t.widget<RawImage>(_raw(i)).image!;expect(raw.isCloneOf(old.image),isTrue);expect(await _hash(t,raw),old.hash);expect(t.getRect(_raw(i)),old.rect);
              expect(find.descendant(of:_card(i),matching:find.text('${1+100*r+i}',skipOffstage:false),skipOffstage:false),findsOneWidget);}
            expect(manager.requests,requests);frames.add(await _paint(t));
          }
        }finally{debugOnRebuildDirtyWidget=previous;}
        expect(cardBuilds,ids.length*6);expect(portraitBuilds,_stock?cardBuilds:0);expect(octoBuilds,_stock?cardBuilds:0);expect(frames.toSet(),hasLength(6));
        debugPrintSynchronously('CHAR_CARD_ART_BUILDS $tag cards=$cardBuilds portraits=$portraitBuilds octos=$octoBuilds mounted=${ids.length} requests=${requests.length}');debugPrintSynchronously('CHAR_CARD_ART_SNAPSHOTS $tag ${frames.join(",")}');
        firstFocus.unfocus();await t.pumpAndSettle();
        final rail=t.widget<ListView>(find.byType(ListView)).controller!;rail.jumpTo(rail.position.maxScrollExtent);await t.pumpAndSettle();expect(_card(11,skipOffstage:true).hitTestable(),findsOneWidget);
        await _waitImages(t,_mounted(),'$tag rail end');await paint('scroll-end');rail.jumpTo(0);await t.pumpAndSettle();await _waitImages(t,_mounted(),'$tag rail return');
        for(final i in ids){expect(t.widget<RawImage>(_raw(i)).image!.isCloneOf(shots[i]!.image),isTrue);}expect(manager.requests.where((r)=>urls.contains(r.$1)).length,requests.length);await paint('scroll-return');
        state.value=[_hit(0,revision:6,url:_bad,name:'تالف'),...state.value.skip(1)];await t.pump();
        final error=find.descendant(of:_card(0),matching:find.byType(ThumbnailErrorPlaceholder));await _wait(t,()=>error.evaluate().length==1,'$tag actual corrupt portrait');await t.pumpAndSettle();
        expect(_raw(0),findsNothing);expect(t.widget<ThumbnailErrorPlaceholder>(error).label,'تالف');expect(t.widget<CharacterPosterCard>(_card(0)).character.name,'تالف');expect(manager.requests.where((r)=>r.$1==_bad).length,1);await paint('error');
        settings.value=(theme:AppTheme.createLightTheme(null),locale:const Locale('en'));await t.pumpAndSettle();expect(t.widget<ThumbnailErrorPlaceholder>(error).label,'تالف');expect(find.text('تالف'),findsWidgets);await paint('error-light-locale');
        state.value=[_hit(0,revision:6,url:_url(6),name:'صورة جديدة'),...state.value.skip(1)];await t.pump();await _waitImages(t,[0],'$tag actual replacement');
        final replacement=t.widget<CharacterPortraitImage>(_portrait(0));expect(replacement.url,_url(6));expect(replacement.name,'صورة جديدة');expect(await t.widget<OctoImage>(_octo(0)).image.obtainKey(ImageConfiguration.empty),isNot(shots[0]!.key));expect(t.widget<RawImage>(_raw(0)).image!.isCloneOf(shots[0]!.image),isFalse);await _verifyReference(t,0,art[_url(6)]!,tag:'$tag replacement');await paint('replacement');
        final standardKey=await t.widget<OctoImage>(_octo(0)).image.obtainKey(ImageConfiguration.empty);highQualityArtwork.value=true;await t.pump();await _wait(t,()=>_raw(0).evaluate().isNotEmpty&&t.widget<RawImage>(_raw(0)).image!.width>320,'$tag quality');await _waitImages(t,_mounted(),'$tag quality settled');
        final highKey=await t.widget<OctoImage>(_octo(0)).image.obtainKey(ImageConfiguration.empty);expect(highKey,isNot(standardKey));await _verifyReference(t,0,art[_url(6)]!,tag:'$tag high');await paint('quality');
        t.view.physicalSize=logical*3;t.view.devicePixelRatio=3;await t.pump();await _waitImages(t,_mounted(),'$tag DPR settled');expect(await t.widget<OctoImage>(_octo(0)).image.obtainKey(ImageConfiguration.empty),isNot(highKey));await _verifyReference(t,0,art[_url(6)]!,tag:'$tag DPR');await paint('dpr');
        final resized=platform==TargetPlatform.windows?const Size(1200,700):const Size(844,390);t.view.physicalSize=resized*3;await t.pump();await _waitImages(t,_mounted(),'$tag resized layout');expect(_card(0,skipOffstage:true).hitTestable(),findsOneWidget);await _verifyReference(t,0,art[_url(6)]!,tag:'$tag viewport');await paint('viewport');expect(t.takeException(),isNull);
      }finally{await t.pumpWidget(const SizedBox.shrink());await t.pump();for(final shot in shots.values){shot.image.dispose();}state.dispose();settings.dispose();CachedNetworkImageProvider.defaultCacheManager=priorManager;highQualityArtwork.value=oldQuality;imageCache..clear()..clearLiveImages();t.view.reset();}
    },variant:TargetPlatformVariant.only(platform));
  }
  testWidgets('Actual popular character append preserves old portrait processing',(t) async {
    final tag='popular-android';final manager=_LocalPhotos(files);CachedNetworkImageProvider.defaultCacheManager=manager;
    final oldQuality=highQualityArtwork.value;highQualityArtwork.value=false;imageCache..clear()..clearLiveImages();
    t.view.physicalSize=const Size(780,1688);t.view.devicePixelRatio=2;
    final storage=MemoryStorageService();final catalogue=_Catalogue(storage);
    final frames=<String>[];
    try {
      await t.pumpWidget(ProviderScope(overrides:[storageServiceProvider.overrideWithValue(storage),activeProviderProvider.overrideWithValue(catalogue),extensionManagerProvider.overrideWithValue([catalogue])],child:MaterialApp(locale:const Locale('ar'),theme:AppTheme.createPaletteTheme(AppTheme.oceanPalette),localizationsDelegates:AppLocalizations.localizationsDelegates,supportedLocales:AppLocalizations.supportedLocales,debugShowCheckedModeBanner:false,
        home:const RepaintBoundary(key:_root,child:CharactersScreen.popular(title:'الشخصيات الأكثر شهرة')),
      )));
      await t.pump();expect(catalogue.pages,[0]);catalogue.requests.single.complete(_page(0,more:true));await t.pump();
      await _waitImages(t,_mounted(),'$tag initial');expect(_card(0,skipOffstage:true).hitTestable(),findsOneWidget);
      for(final id in _mounted().where((i)=>i<6)){await _verifyReference(t,id,art[_url(id%6)]!,tag:'$tag initial');}
      final requests=manager.requests.toList();expect(requests.length,6);expect(requests.map((r)=>r.$1).toSet(),{for(var i=0;i<6;i++) _url(i)});expect(requests.every((r)=>!r.$2),isTrue);
      final grid=find.byType(GridView);final scroll=t.widget<GridView>(grid).controller!;frames.add(await _paint(t));
      for(var page=1;page<=2;page++) {
        scroll.jumpTo(scroll.position.maxScrollExtent);await t.pump(const Duration(milliseconds:16));expect(catalogue.pages,List<int>.generate(page+1,(i)=>i));expect(catalogue.requests.last.isCompleted,isFalse);
        var ids=_mounted();expect(ids,isNotEmpty);await _wait(t,()=>ids.every((id)=>_raw(id).evaluate().length==1),'$tag page$page old photos');await t.pump(const Duration(milliseconds:1100));await t.pump();
        final focusId=_mounted(visible:true).first;
        final focus=t.widget<Focus>(find.descendant(of:find.descendant(of:_card(focusId),matching:find.byType(CardsWrapper)),matching:find.byType(Focus)).first).focusNode!;
        focus.requestFocus();
        await t.pump();
        // Pending-page shimmer is deliberately infinite. Wait bounded frames
        // for the actual focus reveal/scroll, rather than all tickers.
        var settleFrames=0, idleFrames=0;
        for(;settleFrames<180&&idleFrames<2;settleFrames++) {
          await t.pump(const Duration(milliseconds:16));
          final settled=settleFrames>=25&&FocusManager.instance.primaryFocus==focus&&!scroll.position.isScrollingNotifier.value;
          idleFrames=settled?idleFrames+1:0;
        }
        debugPrintSynchronously('CHAR_CARD_ART_READY $tag page$page focus reveal frames=$settleFrames idle=$idleFrames pixels=${scroll.position.pixels}');
        expect(idleFrames,2,reason:'$tag page$page focus reveal must settle');
        expect(scroll.position.isScrollingNotifier.value,isFalse);
        expect(FocusManager.instance.primaryFocus,same(focus));
        ids=_mounted();await _wait(t,()=>ids.every((id)=>_raw(id).evaluate().length==1),'$tag page$page focused old photos');
        final before=<int,_Shot>{};
        final cardCounts=Map<Element,int>.identity(),portraitCounts=Map<Element,int>.identity(),octoCounts=Map<Element,int>.identity();
        final previous=debugOnRebuildDirtyWidget;
        try {
          for(final id in ids){final shot=await _shot(t,id);before[id]=shot;cardCounts[shot.card]=0;portraitCounts[shot.portrait]=0;octoCounts[shot.octo]=0;}
          debugOnRebuildDirtyWidget=(element,builtOnce){previous?.call(element,builtOnce);if(cardCounts.containsKey(element))cardCounts[element]=cardCounts[element]!+1;if(portraitCounts.containsKey(element))portraitCounts[element]=portraitCounts[element]!+1;if(octoCounts.containsKey(element))octoCounts[element]=octoCounts[element]!+1;};
          catalogue.requests.last.complete(_page(page,more:page<2));await t.pump();await _waitImages(t,_mounted(),'$tag page$page appended');
          final retained=[for(final id in ids) if(_card(id).evaluate().length==1&&identical(t.element(_card(id)),before[id]!.card))id];
          expect(retained,isNotEmpty);expect(retained,contains(focusId));expect(FocusManager.instance.primaryFocus,same(focus));expect(t.widget<GridView>(grid).controller,same(scroll));
          var cards=0,portraits=0,octos=0;
          for(final id in retained){final old=before[id]!;expect(t.element(_portrait(id)),same(old.portrait));expect(t.element(_octo(id)),same(old.octo));expect(identical(t.widget<CharacterPortraitImage>(_portrait(id)),old.config),!_stock);
            final provider=t.widget<OctoImage>(_octo(id)).image;expect(identical(provider,old.provider),!_stock);expect(await provider.obtainKey(ImageConfiguration.empty),old.key);
            final raw=t.widget<RawImage>(_raw(id)).image!;expect(raw.isCloneOf(old.image),isTrue);expect(await _hash(t,raw),old.hash);expect(t.getRect(_raw(id)),old.rect);
            final hero=t.widget<Hero>(find.descendant(of:_card(id),matching:find.byType(Hero,skipOffstage:false),skipOffstage:false));expect(hero.tag,'character-$id');
            cards+=cardCounts[old.card]!;portraits+=portraitCounts[old.portrait]!;octos+=octoCounts[old.octo]!;
          }
          expect(cards,greaterThanOrEqualTo(retained.length));expect(portraits,_stock?cards:0);expect(octos,_stock?cards:0);expect(manager.requests,requests);
          debugPrintSynchronously('CHAR_CARD_ART_POPULAR_BUILDS page=$page retained=${retained.length} cards=$cards portraits=$portraits octos=$octos');frames.add(await _paint(t));
        }finally{debugOnRebuildDirtyWidget=previous;for(final shot in before.values){shot.image.dispose();}}
        focus.unfocus();await t.pumpAndSettle();
      }
      expect(t.widget<GridView>(grid).childrenDelegate.estimatedChildCount,72);
      final scroller=find.descendant(of:grid,matching:find.byWidgetPredicate((w)=>w is Scrollable&&w.axisDirection==AxisDirection.down));
      expect(scroller,findsOneWidget);
      Future<void> reveal(int id,double delta,String phase) async {
        final target=_card(id,skipOffstage:true);
        await t.scrollUntilVisible(target,delta,scrollable:scroller,maxScrolls:40);
        expect(target,findsOneWidget,reason:'$tag $phase onstage');
        // Center the real card as far as the actual grid allows; do not
        // assume a previously estimated scroll extent is still active.
        await Scrollable.ensureVisible(t.element(target),alignment:0.5);
        await t.pumpAndSettle();
        await _waitImages(t,_mounted(),'$tag $phase');
        debugPrintSynchronously('CHAR_CARD_ART_READY $tag $phase id=$id mounted=${_mounted()} visible=${_mounted(visible:true)} hit=${target.hitTestable().evaluate().length} pixels=${scroll.position.pixels}/${scroll.position.maxScrollExtent}');
        expect(target.hitTestable(),findsOneWidget,reason:'$tag $phase must be hittable');
      }
      await reveal(71,260,'final page');
      await _verifyReference(t,71,art[_url(71%6)]!,tag:'$tag last');
      frames.add(await _paint(t));
      await reveal(0,-260,'warm first');
      expect(manager.requests,requests);
      frames.add(await _paint(t));
      expect(catalogue.pages,[0,1,2]);debugPrintSynchronously('CHAR_CARD_ART_POPULAR_FRAMES ${frames.join(",")}');expect(t.takeException(),isNull);
    }finally{for(var i=0;i<catalogue.requests.length;i++){final gate=catalogue.requests[i];if(!gate.isCompleted) gate.complete(AnimeWitcherCharacterPage(items:const[],page:i,hasMore:false));}await t.pumpWidget(const SizedBox.shrink());await t.pump();CachedNetworkImageProvider.defaultCacheManager=priorManager;highQualityArtwork.value=oldQuality;imageCache..clear()..clearLiveImages();t.view.reset();}
  },variant:TargetPlatformVariant.only(TargetPlatform.android));
}
