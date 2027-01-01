import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/features/library/domain/custom_library_list.dart';
import 'package:animewitcher/features/library/presentation/widgets/custom_lists_screen.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../support/custom_cover_cache_fixture.dart';

const _a = 'https://custom-cover.fixture.invalid/a.png';
const _b = 'https://custom-cover.fixture.invalid/b.png';
const _bad = 'https://custom-cover.fixture.invalid/bad.png';

Future<Uint8List> _png(Color first, Color second) async {
  final pictureRecorder = ui.PictureRecorder();
  ui.Canvas(pictureRecorder)
    ..drawColor(const Color(0x00000000), BlendMode.src)
    ..drawRect(const Rect.fromLTWH(16,16,304,928), Paint()..color = first)
    ..drawRect(const Rect.fromLTWH(320,16,304,928), Paint()..color = second);
  final picture = pictureRecorder.endRecording();
  final image = picture.toImageSync(640,960);
  picture.dispose();
  try {return Uint8List.sublistView((await image.toByteData(format: ui.ImageByteFormat.png))!);}
  finally {image.dispose();}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform originalPaths;
  late BaseCacheManager originalCache;
  late MeasuredCoverCache local;
  final encoded = <String, Uint8List>{};
  var network = 0;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('aw-custom-cover-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = CoverFixturePaths(directory.path);
    originalCache = CachedNetworkImageProvider.defaultCacheManager;
    local = MeasuredCoverCache(Config('aw_custom_cover_fixture', repo: JsonCacheInfoRepository(databaseName: 'aw_custom_cover_fixture'), fileService: HttpFileService(httpClient: MockClient((request) async {
      network++;
      return http.Response('fixture expected local disk',404);
    }))));
    CachedNetworkImageProvider.defaultCacheManager = local;
    encoded[_a] = await _png(const Color(0xff28619d), const Color(0xffc94b36));
    encoded[_b] = await _png(const Color(0xffc94b36), const Color(0xff28619d));
    encoded[_bad] = Uint8List.fromList([1,2,3,4]);
    for (final entry in encoded.entries) {
      await local.putFile(entry.key, entry.value, fileExtension: 'png', maxAge: const Duration(hours: 1));
    }
  });
  tearDownAll(() async {
    CachedNetworkImageProvider.defaultCacheManager = originalCache;
    try {await local.dispose(); await directory.delete(recursive:true);}
    finally {PathProviderPlatform.instance = originalPaths;}
  });
  testWidgets('Picker and list share actual poster backing at each density, retaining their own slot geometry', (tester) async {
    final cache = PaintingBinding.instance.imageCache;
    cache..clear()..clearLiveImages();
    local.clearCounters();
    final beforeNetwork = network;
    addTearDown(() {tester.view.reset(); cache..clear()..clearLiveImages();});
    const view = Size(800,600);
    void density(double dpr) {
      tester.view.physicalSize = view * dpr;
      tester.view.devicePixelRatio = dpr;
    }
    density(2);
    const capture = ValueKey('c39-cover-direct');
    double? mediaDpr;
    final platform = ThemeData().platform.name;
    void copies(String url, int expected) {
      expect(local.reads[url] ?? 0, expected);
      expect(local.bytes[url] ?? 0, expected * encoded[url]!.length);
    }
    CustomListCover cover(String url) => CustomListCover.poster(animeId:'fixture-id', posterUrl:url);
    Future<void> mount(CustomListCover selection, double width, double height) => tester.pumpWidget(MaterialApp(builder: (context, child) => RepaintBoundary(key: capture, child: mediaDpr == null ? child! : MediaQuery(data: MediaQuery.of(context).copyWith(devicePixelRatio: mediaDpr), child: child!)), home: Scaffold(body: Center(child: CustomListCoverView(key: ValueKey((selection, width, height)), cover: selection, width:width, height:height)))));
    final raw = find.byWidgetPredicate((w) => w is RawImage && w.image != null);
    Future<ui.Image> readCover(String url, double width, double height, int budget) async {
      await mount(cover(url), width,height);
      final networkImage = find.byWidgetPredicate((widget) => coverFixtureSource(widget)?.url == url);
      expect(networkImage, findsOneWidget);
      final mounted = tester.widget<OctoImage>(networkImage);
      expectCoverProvider(mounted, url, budget);
      final source = CachedNetworkImageProvider(url);
      final key = await ResizeImage.resizeIfNeeded(budget,null,source).obtainKey(ImageConfiguration.empty);
      expect(await mounted.image.obtainKey(ImageConfiguration.empty), key);
      final expectedWidth = budget.clamp(0, 640);
      bool ready() => tester.widgetList<RawImage>(raw).any((w) => w.image!.width == expectedWidth) && cache.statusForKey(key).keepAlive;
      for (var attempt=0; attempt<120 && !ready(); attempt++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds:8)));
        await tester.pump(const Duration(milliseconds:30));
      }
      await tester.pump(const Duration(seconds:2));
      await tester.pumpAndSettle();
      expect(ready(),isTrue);
      final imageWidget = tester.widget<RawImage>(raw);
      final image = imageWidget.image!;
      expect(image.width,expectedWidth);
      expect(image.height,expectedWidth*3~/2);
      expect(imageWidget.fit,BoxFit.cover);
      expect(tester.getSize(raw),Size(width,height));
      expect(tester.getSize(find.byType(CustomListCoverView)),Size(width,height));
      expect(cache.statusForKey(source).tracked,isFalse);
      final pixels = (await tester.runAsync(() => image.toByteData(format:ui.ImageByteFormat.rawRgba)))!;
      int sample(double x,double y) => pixels.getUint32(((image.height*y).floor()*image.width+(image.width*x).floor())*4);
      expect(pixels.getUint32(0),0);
      expect(sample(.25,.5),url==_a ? 0x28619dff : 0xc94b36ff);
      expect(sample(.75,.5),url==_a ? 0xc94b36ff : 0x28619dff);
      final hash = await verifyCoverRgba(tester, image, encoded[url]!, budget);
      final frame = await coverFrameHash(tester, capture);
      final (requests, results, reads, bytes) = local.counts(url);
      debugPrintSynchronously('C39_COVER_DIRECT $platform $url size=${width}x$height budget=$budget decoded=${image.width}x${image.height} requests=$requests results=$results reads=$reads bytes=$bytes rgba=$hash frame=$frame');
      return image;
    }
    final first = (await readCover(_a,48,48,96)).clone();
    addTearDown(first.dispose);
    final perDecode = nativeCustomCoverCopy(96) ? 0 : 1;
    copies(_a,perDecode);
    expect(local.results[_a],1);
    final retained = cache.currentSizeBytes;
    expect(retained,96*144*4);
    for (final size in [44.0,48.0,44.0,48.0]) {
      final photo = await readCover(_a,size,size,96);
      expect(photo.isCloneOf(first),isTrue);
      copies(_a,perDecode);
      expect(local.results[_a],1);
      expect(cache.currentSizeBytes,retained);
    }
    debugPrint('CUSTOM_COVER dpr=2 entries=${cache.currentSize} bytes=$retained (old pair ${96*144*4+88*132*4}) reads=${local.reads[_a]}');
    density(2.5);
    final dense = (await readCover(_a,48,48,120)).clone();
    addTearDown(dense.dispose);
    expect(dense.isCloneOf(first),isFalse);
    expect((await readCover(_a,44,44,120)).isCloneOf(dense),isTrue);
    copies(_a,2*perDecode);
    expect((await readCover(_b,44,44,120)).isCloneOf(dense),isFalse);
    copies(_b,perDecode);
    await readCover(_a,44,56,110);
    await readCover(_a,32,32,80);
    await readCover(_a,56,56,140);
    copies(_a,5*perDecode);
    expect(local.results[_a],5);
    expect(local.results[_b],1);
    // The existing width expression still produces a ResizeImage key even
    // at the full-source boundary; only the loader stays on the stock path.
    mediaDpr = 40;
    await readCover(_a,48,48,1920);
    copies(_a,5*perDecode+1);
    expect(local.results[_a],6);
    expect(local.requests.every((entry) => entry.key == null && entry.headers == null && entry.progress), isTrue);
    expect(network,beforeNetwork);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant(<TargetPlatform>{TargetPlatform.android,TargetPlatform.iOS,TargetPlatform.windows}));

  testWidgets('Preset and invalid cached poster retain the local preset fallback', (tester) async {
    final cache = PaintingBinding.instance.imageCache;
    cache..clear()..clearLiveImages();
    local.clearCounters();
    final beforeNetwork = network;
    addTearDown(() {tester.view.reset(); cache..clear()..clearLiveImages();});
    tester.view.physicalSize = const Size(1600,1200);
    tester.view.devicePixelRatio = 2;
    const errorCapture = ValueKey('c39-cover-error-direct');
    Future<void> mount(CustomListCover cover) => tester.pumpWidget(MaterialApp(builder: (_, child) => RepaintBoundary(key: errorCapture, child: child!), home: Scaffold(body: Center(child: CustomListCoverView(cover:cover,width:44,height:44)))));
    final initial = CustomListCover.defaultCover;
    await mount(initial);
    expect(find.byWidgetPredicate((w) => coverFixtureSource(w) != null),findsNothing);
    expect(find.text(initial.preset.symbol),findsOneWidget);
    expect(local.reads,isEmpty);
    final corrupt = CustomListCover.poster(animeId:'fixture-id',posterUrl:_bad);
    await mount(corrupt);
    final provider = ResizeImage.resizeIfNeeded(96,null,CachedNetworkImageProvider(_bad));
    final key = await provider.obtainKey(ImageConfiguration.empty);
    final leaf = find.byWidgetPredicate((w) => coverFixtureSource(w)?.url == _bad);
    expectCoverProvider(tester.widget<OctoImage>(leaf), _bad, 96);
    expect(await tester.widget<OctoImage>(leaf).image.obtainKey(ImageConfiguration.empty), key);
    for (var attempt=0; attempt<120 && ((local.results[_bad]??0)==0 || cache.statusForKey(key).pending); attempt++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds:8)));
      await tester.pump(const Duration(milliseconds:30));
    }
    await tester.pump(const Duration(seconds:2));
    await tester.pumpAndSettle();
    final copies = nativeCustomCoverCopy(96) ? 0 : 1;
    expect(local.reads[_bad] ?? 0,copies);
    expect(local.bytes[_bad] ?? 0,copies*encoded[_bad]!.length);
    expect(local.results[_bad],1);
    expect(cache.statusForKey(key).pending,isFalse);
    expect(find.byWidgetPredicate((w) => w is RawImage && w.image != null),findsNothing);
    expect(find.text(corrupt.preset.symbol),findsOneWidget);
    expect(tester.getSize(find.byType(CustomListCoverView)),const Size.square(44));
    final (requests, results, reads, bytes) = local.counts(_bad);
    debugPrintSynchronously('C39_COVER_DIRECT_ERROR ${ThemeData().platform.name} $_bad requests=$requests results=$results reads=$reads bytes=$bytes frame=${await coverFrameHash(tester, errorCapture)}');
    expect(network,beforeNetwork);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant(<TargetPlatform>{TargetPlatform.android,TargetPlatform.iOS,TargetPlatform.windows}));
}
