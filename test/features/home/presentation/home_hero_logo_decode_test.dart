import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_hero_carousel.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:visibility_detector/visibility_detector.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override Future<String?> getTemporaryPath() async => root;
  @override Future<String?> getApplicationSupportPath() async => root;
}
const _logos = [('wide', 2800, 960), ('tall', 1200, 2400), ('small', 120, 60)];
String _url(String name) => 'https://home-logo.fixture.invalid/$name.png';
Future<Uint8List> _png(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)..drawColor(const Color(0x00000000), BlendMode.src);
  canvas.drawRect(Rect.fromLTRB(width * .1, height * .1, width * .5, height * .9), Paint()..color = const Color(0xff28619d));
  canvas.drawRect(Rect.fromLTRB(width * .5, height * .1, width * .9, height * .9), Paint()..color = const Color(0xffc94b36));
  final picture = recorder.endRecording();
  final image = picture.toImageSync(width, height);
  picture.dispose();
  try {
    return Uint8List.sublistView((await image.toByteData(format: ui.ImageByteFormat.png))!);
  } finally {image.dispose();}
}
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform originalPaths;
  late BaseCacheManager originalCache;
  late CacheManager local;
  var network = 0;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('aw-home-logo-fixture-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    originalCache = CachedNetworkImageProvider.defaultCacheManager;
    local = CacheManager(Config('aw_home_logo_fixture', repo: JsonCacheInfoRepository(databaseName: 'aw_home_logo_fixture'), fileService: HttpFileService(httpClient: MockClient((request) async {
      network++;
      return http.Response('fixture should use disk', 404);
    }))));
    CachedNetworkImageProvider.defaultCacheManager = local;
    for (final (name, width, height) in _logos) {
      await local.putFile(_url(name), await _png(width, height), fileExtension: 'png', maxAge: const Duration(hours: 1));
    }
  });
  tearDownAll(() async {
    CachedNetworkImageProvider.defaultCacheManager = originalCache;
    try {await local.dispose(); await directory.delete(recursive: true);} finally {PathProviderPlatform.instance = originalPaths;}
  });
  for (final (name, sourceWidth, sourceHeight) in _logos) {
    final compact = name == 'tall';
    final platform = compact ? TargetPlatform.android : TargetPlatform.linux;
    final dpr = name == 'small' ? 1.5 : 2.0;
    final logical = compact ? const Size(844, 390) : const Size(1280, 800);
    final slot = compact ? const Size(220, 88) : const Size(300, 140);
    final highBudget = name == 'wide' ? 768 : 576;
    final standardBudget = compact ? 440 : name == 'small' ? 450 : 600;
    testWidgets('Home $name logo decodes enough for its contain slot without original-size memory', (tester) async {
      final cache = PaintingBinding.instance.imageCache;
      cache..clear()..clearLiveImages();
      final oldQuality = highQualityArtwork.value;
      final oldFallback = artworkFallbackEnabled.value;
      final oldUnreachable = malArtworkUnreachable.value;
      final visibility = VisibilityDetectorController.instance;
      final oldInterval = visibility.updateInterval;
      highQualityArtwork.value = true;
      artworkFallbackEnabled.value = false;
      malArtworkUnreachable.value = false;
      visibility.updateInterval = Duration.zero;
      tester.view.physicalSize = logical * dpr;
      tester.view.devicePixelRatio = dpr;
      final ratioOverride = ValueNotifier<double?>(null);
      addTearDown(ratioOverride.dispose);
      addTearDown(() {
        visibility.notifyNow(); visibility.updateInterval = oldInterval;
        tester.view.reset(); highQualityArtwork.value = oldQuality;
        artworkFallbackEnabled.value = oldFallback;
        malArtworkUnreachable.value = oldUnreachable;
        cache..clear()..clearLiveImages();
      });
      final url = _url(name);
      final item = MultimediaItem(title: 'Home logo fixture', url: 'https://home-logo.fixture.invalid/title/$name', posterUrl: '', logoUrl: url);
      final beforeNetwork = network;
      await tester.pumpWidget(ProviderScope(overrides: [
        deviceProfileProvider.overrideWith((_) async => DeviceProfile(isDesktopOS: !compact)),
      ], child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: ValueListenableBuilder<double?>(valueListenable: ratioOverride,
          builder: (context, ratio, _) => MediaQuery(data: MediaQuery.of(context).copyWith(devicePixelRatio: ratio ?? MediaQuery.devicePixelRatioOf(context)), child: HomeHeroCarousel(movies: [item], onTap: (_) {}, onPlay: (_) {})),
        )),
      )));
      final logo = find.byWidgetPredicate((w) {
        if (w is! OctoImage) return false;
        final provider = w.image is ResizeImage ? (w.image as ResizeImage).imageProvider : w.image;
        return provider is CachedNetworkImageProvider && provider.url == url;
      });
      final raw = find.descendant(of: logo, matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null));
      Future<void> waitFor(int width, Object key) async {
        bool ready() => tester.widgetList<RawImage>(raw).any((widget) => widget.image?.width == width) && cache.statusForKey(key).keepAlive;
        for (var attempt = 0; attempt < 120 && !ready(); attempt++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8)));
          await tester.pump(const Duration(milliseconds: 30));
        }
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        expect(ready(), isTrue);
      }
      final original = CachedNetworkImageProvider(url);
      for (final high in [true, false]) {
        highQualityArtwork.value = high;
        await tester.pump();
        final budget = high ? highBudget : standardBudget;
        final leaf = tester.widget<OctoImage>(logo);
        final resized = leaf.image as ResizeImage;
        expect(resized.width, budget);
        final source = resized.imageProvider as QueuedPosterImageProvider;
        expect(source, original);
        expect(source.cacheManager, isNull);
        expect(source.reportProgress, isTrue);
        final key = await ResizeImage.resizeIfNeeded(budget, null, original).obtainKey(ImageConfiguration.empty);
        expect(await leaf.image.obtainKey(ImageConfiguration.empty), key);
        final width = sourceWidth < budget ? sourceWidth : budget;
        await waitFor(width, key);
        final widget = tester.widget<RawImage>(raw.first);
        final frame = widget.image!;
        expect(frame.width, width);
        expect(frame.height, closeTo(width * sourceHeight / sourceWidth, 1));
        expect(tester.getSize(raw.first), slot);
        expect(widget.fit, BoxFit.contain);
        expect(widget.alignment, Alignment.bottomCenter);
        final rendered = applyBoxFit(BoxFit.contain, Size(frame.width.toDouble(), frame.height.toDouble()), slot).destination;
        final reference = applyBoxFit(BoxFit.contain, Size(sourceWidth.toDouble(), sourceHeight.toDouble()), slot).destination;
        expect(rendered.width, closeTo(reference.width, .5));
        expect(rendered.height, closeTo(reference.height, .5));
        if (sourceWidth >= budget) {
          expect(frame.width, greaterThanOrEqualTo(rendered.width * dpr - 1));
          expect(frame.height, greaterThanOrEqualTo(rendered.height * dpr - 1));
        }
        final rgba = (await tester.runAsync(() => frame.toByteData(format: ui.ImageByteFormat.rawRgba)))!;
        int at(double x, double y) => rgba.getUint32(((frame.height * y).floor() * frame.width + (frame.width * x).floor()) * 4);
        expect(rgba.getUint32(0), 0, reason: 'transparent logo edge preserved');
        expect(at(.25, .5), 0x28619dff);
        expect(at(.75, .5), 0xc94b36ff);
        expect(cache.statusForKey(original).tracked, isFalse);
        final bytes = frame.width * frame.height * 4;
        if (sourceWidth > budget) expect(bytes, lessThan(sourceWidth * sourceHeight * 4));
        debugPrint('HOME_LOGO $name HQ=$high ${frame.width}x${frame.height} rgba=$bytes');
      }
      if (name == 'wide') {
        highQualityArtwork.value = true;
        ratioOverride.value = 7;
        await tester.pump();
        final source = tester.widget<OctoImage>(logo).image;
        expect(source, isA<CachedNetworkImageProvider>());
        expect(source, isNot(isA<QueuedPosterImageProvider>()));
        await waitFor(sourceWidth, original);
        expect(tester.widget<RawImage>(raw.first).image!.height, sourceHeight);
        expect(tester.getSize(raw.first), slot);
        expect(cache.statusForKey(original).keepAlive, isTrue);
      }
      expect(network, beforeNetwork);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: TargetPlatformVariant.only(platform));
  }
}
