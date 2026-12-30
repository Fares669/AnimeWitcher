import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/features/library/domain/custom_library_list.dart';
import 'package:animewitcher/features/library/presentation/widgets/custom_lists_screen.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:file/file.dart' as package_file;
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const _a = 'https://custom-cover.fixture.invalid/a.png';
const _b = 'https://custom-cover.fixture.invalid/b.png';
const _bad = 'https://custom-cover.fixture.invalid/bad.png';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override Future<String?> getTemporaryPath() async => root;
  @override Future<String?> getApplicationSupportPath() async => root;
}

class _ReadFile implements package_file.File {
  _ReadFile(this.delegate, this.onRead);
  final package_file.File delegate;
  final VoidCallback onRead;
  @override String get path => delegate.path;
  @override package_file.FileSystem get fileSystem => delegate.fileSystem;
  @override Future<Uint8List> readAsBytes() async {
    final bytes = await delegate.readAsBytes();
    onRead();
    return bytes;
  }
  @override dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MeasuredCache extends CacheManager {
  _MeasuredCache(super.config);
  final reads = <String,int>{};
  final results = <String,int>{};
  @override
  Stream<FileResponse> getFileStream(String url, {String? key, Map<String,String>? headers, bool withProgress = false}) => super.getFileStream(url, key: key, headers: headers, withProgress: withProgress).map((response) {
    if (response is! FileInfo) return response;
    results.update(url, (count) => count + 1, ifAbsent: () => 1);
    return FileInfo(_ReadFile(response.file, () => reads.update(url, (count) => count + 1, ifAbsent: () => 1)), response.source, response.validTill, response.originalUrl, statusCode: response.statusCode);
  });
}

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
  late _MeasuredCache local;
  var network = 0;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('aw-custom-cover-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    originalCache = CachedNetworkImageProvider.defaultCacheManager;
    local = _MeasuredCache(Config('aw_custom_cover_fixture', repo: JsonCacheInfoRepository(databaseName: 'aw_custom_cover_fixture'), fileService: HttpFileService(httpClient: MockClient((request) async {
      network++;
      return http.Response('fixture expected local disk',404);
    }))));
    CachedNetworkImageProvider.defaultCacheManager = local;
    await local.putFile(_a, await _png(const Color(0xff28619d), const Color(0xffc94b36)), fileExtension:'png');
    await local.putFile(_b, await _png(const Color(0xffc94b36), const Color(0xff28619d)), fileExtension:'png');
    await local.putFile(_bad, Uint8List.fromList([1,2,3,4]), fileExtension:'png');
  });
  tearDownAll(() async {
    CachedNetworkImageProvider.defaultCacheManager = originalCache;
    try {await local.dispose(); await directory.delete(recursive:true);}
    finally {PathProviderPlatform.instance = originalPaths;}
  });
  testWidgets('Picker and list share actual poster backing at each density, retaining their own slot geometry', (tester) async {
    final cache = PaintingBinding.instance.imageCache;
    cache..clear()..clearLiveImages();
    local.reads.clear(); local.results.clear();
    final beforeNetwork = network;
    addTearDown(() {tester.view.reset(); cache..clear()..clearLiveImages();});
    const view = Size(800,600);
    void density(double dpr) {
      tester.view.physicalSize = view * dpr;
      tester.view.devicePixelRatio = dpr;
    }
    density(2);
    CustomListCover cover(String url) => CustomListCover.poster(animeId:'fixture-id', posterUrl:url);
    Future<void> mount(CustomListCover selection, double width, double height) => tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: CustomListCoverView(key: ValueKey((selection, width, height)), cover: selection, width:width, height:height)))));
    final raw = find.byWidgetPredicate((w) => w is RawImage && w.image != null);
    Future<ui.Image> readCover(String url, double width, double height, int budget) async {
      await mount(cover(url), width,height);
      final networkImage = find.byType(CachedNetworkImage);
      expect(tester.widget<CachedNetworkImage>(networkImage).imageUrl, url);
      expect(tester.widget<CachedNetworkImage>(networkImage).memCacheWidth,budget);
      final source = CachedNetworkImageProvider(url);
      final key = await ResizeImage.resizeIfNeeded(budget,null,source).obtainKey(ImageConfiguration.empty);
      bool ready() => tester.widgetList<RawImage>(raw).any((w) => w.image!.width == budget) && cache.statusForKey(key).keepAlive;
      for (var attempt=0; attempt<120 && !ready(); attempt++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds:8)));
        await tester.pump(const Duration(milliseconds:30));
      }
      await tester.pump(const Duration(seconds:2));
      await tester.pumpAndSettle();
      expect(ready(),isTrue);
      final imageWidget = tester.widget<RawImage>(raw);
      final image = imageWidget.image!;
      expect(image.width,budget);
      expect(image.height,budget*3~/2);
      expect(imageWidget.fit,BoxFit.cover);
      expect(tester.getSize(raw),Size(width,height));
      expect(tester.getSize(find.byType(CustomListCoverView)),Size(width,height));
      expect(cache.statusForKey(source).tracked,isFalse);
      final pixels = (await tester.runAsync(() => image.toByteData(format:ui.ImageByteFormat.rawRgba)))!;
      int sample(double x,double y) => pixels.getUint32(((image.height*y).floor()*image.width+(image.width*x).floor())*4);
      expect(pixels.getUint32(0),0);
      expect(sample(.25,.5),url==_a ? 0x28619dff : 0xc94b36ff);
      expect(sample(.75,.5),url==_a ? 0xc94b36ff : 0x28619dff);
      return image;
    }
    final first = (await readCover(_a,48,48,96)).clone();
    addTearDown(first.dispose);
    expect(local.reads[_a],1);
    expect(local.results[_a],1);
    final retained = cache.currentSizeBytes;
    expect(retained,96*144*4);
    for (final size in [44.0,48.0,44.0,48.0]) {
      final photo = await readCover(_a,size,size,96);
      expect(photo.isCloneOf(first),isTrue);
      expect(local.reads[_a],1);
      expect(local.results[_a],1);
      expect(cache.currentSizeBytes,retained);
    }
    debugPrint('CUSTOM_COVER dpr=2 entries=${cache.currentSize} bytes=$retained (old pair ${96*144*4+88*132*4}) reads=${local.reads[_a]}');
    density(2.5);
    final dense = (await readCover(_a,48,48,120)).clone();
    addTearDown(dense.dispose);
    expect(dense.isCloneOf(first),isFalse);
    expect((await readCover(_a,44,44,120)).isCloneOf(dense),isTrue);
    expect(local.reads[_a],2);
    expect((await readCover(_b,44,44,120)).isCloneOf(dense),isFalse);
    expect(local.reads[_b],1);
    await readCover(_a,44,56,110);
    await readCover(_a,32,32,80);
    await readCover(_a,56,56,140);
    expect(local.reads[_a],5);
    expect(network,beforeNetwork);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant(<TargetPlatform>{TargetPlatform.android,TargetPlatform.windows}));

  testWidgets('Preset and invalid cached poster retain the local preset fallback', (tester) async {
    final cache = PaintingBinding.instance.imageCache;
    cache..clear()..clearLiveImages();
    local.reads.clear(); local.results.clear();
    final beforeNetwork = network;
    addTearDown(() {tester.view.reset(); cache..clear()..clearLiveImages();});
    tester.view.physicalSize = const Size(1600,1200);
    tester.view.devicePixelRatio = 2;
    Future<void> mount(CustomListCover cover) => tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: CustomListCoverView(cover:cover,width:44,height:44)))));
    final initial = CustomListCover.defaultCover;
    await mount(initial);
    expect(find.byType(CachedNetworkImage),findsNothing);
    expect(find.text(initial.preset.symbol),findsOneWidget);
    expect(local.reads,isEmpty);
    final corrupt = CustomListCover.poster(animeId:'fixture-id',posterUrl:_bad);
    await mount(corrupt);
    final provider = ResizeImage.resizeIfNeeded(96,null,CachedNetworkImageProvider(_bad));
    final key = await provider.obtainKey(ImageConfiguration.empty);
    for (var attempt=0; attempt<120 && ((local.reads[_bad]??0)==0 || cache.statusForKey(key).pending); attempt++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds:8)));
      await tester.pump(const Duration(milliseconds:30));
    }
    await tester.pump(const Duration(seconds:2));
    await tester.pumpAndSettle();
    expect(local.reads[_bad],1);
    expect(cache.statusForKey(key).pending,isFalse);
    expect(find.byWidgetPredicate((w) => w is RawImage && w.image != null),findsNothing);
    expect(find.text(corrupt.preset.symbol),findsOneWidget);
    expect(tester.getSize(find.byType(CustomListCoverView)),const Size.square(44));
    expect(network,beforeNetwork);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
