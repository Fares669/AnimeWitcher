import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const _url = 'https://fixture.invalid/poster.png';
const _replacementUrl = 'https://fixture.invalid/replacement.png';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;

  @override
  Future<String?> getTemporaryPath() async => root;

  @override
  Future<String?> getApplicationSupportPath() async => root;
}

Future<void> _seedDecodedPoster(String url, {int? width}) async {
  final provider = ResizeImage.resizeIfNeeded(
    width,
    null,
    CachedNetworkImageProvider(url, cacheManager: posterCacheManager),
  );
  final key = await provider.obtainKey(ImageConfiguration.empty);
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const Color(0xff123456), ui.BlendMode.src);
  final picture = recorder.endRecording();
  final image = picture.toImageSync(2, 3);
  picture.dispose();
  // Both providers must reuse the same decoded-cache key, without loading files.
  PaintingBinding.instance.imageCache.putIfAbsent(
    key,
    () => OneFrameImageStreamCompleter(
      SynchronousFuture<ImageInfo>(ImageInfo(image: image)),
    ),
  );
}

void _configure(
  WidgetTester tester, {
  Size size = const Size(1000, 1400),
  bool highQuality = false,
}) {
  final previousQuality = highQualityArtwork.value;
  final previousFallback = artworkFallbackEnabled.value;
  final previousUnreachable = malArtworkUnreachable.value;
  highQualityArtwork.value = highQuality;
  artworkFallbackEnabled.value = false;
  malArtworkUnreachable.value = false;
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = size * 2;
  addTearDown(() {
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    highQualityArtwork.value = previousQuality;
    artworkFallbackEnabled.value = previousFallback;
    malArtworkUnreachable.value = previousUnreachable;
    tester.view.resetDevicePixelRatio();
    tester.view.resetPhysicalSize();
  });
}

Widget _app(Widget child) => ProviderScope(
  child: MaterialApp(
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(body: Center(child: child)),
    ),
  ),
);

class _RetryArtwork implements ArtworkFallbackService {
  _RetryArtwork({this.cachedResolution});
  final String? cachedResolution;
  final result = Completer<String?>();
  int lookups = 0;
  @override
  String? cachedAnimeResolution(int malId, {required bool preferBanner}) => cachedResolution;
  @override
  String? cachedTitleResolution(String title) => null;
  @override
  Future<String?> posterFor(int malId) {
    lookups++;
    return result.future;
  }
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Completer<ImageInfo> _pendingPosterFailure(String url) {
  final key = CachedNetworkImageProvider(url, cacheManager: posterCacheManager);
  final frame = Completer<ImageInfo>();
  PaintingBinding.instance.imageCache.putIfAbsent(key, () => OneFrameImageStreamCompleter(frame.future), onError: (_, _) {});
  return frame;
}

Widget _retryPosterApp(_RetryArtwork service, ValueNotifier<String> source) => ProviderScope(
  overrides: [artworkFallbackServiceProvider.overrideWithValue(service)],
  child: MaterialApp(home: Scaffold(body: Center(child: ValueListenableBuilder<String>(
    valueListenable: source,
    builder: (_, url, _) => FallbackPosterImage(
      imageUrl: url, malId: 987651, width: 100, height: 100,
      placeholder: (_) => const SizedBox.shrink(),
      errorWidget: (_) => const Text('Failed artwork fixture'),
    ),
  )))),
);

Future<void> _showPosterFailure(WidgetTester tester, Completer<ImageInfo> failure) async {
  failure.completeError(StateError('fixture no media'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 150));
  expect(find.text('Failed artwork fixture'), findsOneWidget);
}

Widget _card() => SizedBox(
  height: 360,
  child: MultimediaCard(
    imageUrl: _url,
    title: 'Poster title',
    subtitle: 'مسلسل',
    heroTag: 'poster-scope',
    onTap: () {},
  ),
);

CachedNetworkImageProvider _source(OctoImage image) {
  final provider = image.image;
  return (provider is ResizeImage ? provider.imageProvider : provider)
      as CachedNetworkImageProvider;
}

void _expectImagePath(
  WidgetTester tester, {
  required bool queued,
  bool quiet = false,
  required int? decodeWidth,
  String url = _url,
}) {
  final octo = tester.widget<OctoImage>(find.byType(OctoImage));
  final source = _source(octo);
  expect(source.url, url);
  expect(source.cacheManager, same(posterCacheManager));
  expect(queued && quiet, isFalse);
  expect(source is QueuedPosterImageProvider, queued || quiet);
  if (source is QueuedPosterImageProvider) {
    expect(source.reportProgress, decodeWidth == null);
  }
  expect(
    find.byType(CachedNetworkImage),
    queued || quiet ? findsNothing : findsOneWidget,
  );
  expect(find.byKey(ValueKey<String>('$url#0')), findsOneWidget);
  if (decodeWidth == null) {
    expect(octo.image, isNot(isA<ResizeImage>()));
  } else {
    expect(octo.image, isA<ResizeImage>());
    final resized = octo.image as ResizeImage;
    expect(resized.width, decodeWidth);
    expect(resized.height, isNull);
    expect(resized.allowUpscaling, isFalse);
  }
  expect(octo.fadeInDuration, const Duration(milliseconds: 120));
  expect(octo.fadeOutDuration, Duration.zero);
  expect(octo.gaplessPlayback, isTrue);
  expect(octo.filterQuality, FilterQuality.medium);
  expect(octo.alignment, Alignment.center);
  expect(octo.fit, BoxFit.cover);
  expect(octo.width, double.infinity);
  expect(octo.height, double.infinity);
  expect(
    Directionality.of(tester.element(find.byType(OctoImage))),
    TextDirection.rtl,
  );
  expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
  expect(tester.takeException(), isNull);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a constrained Android profile queues resized catalog posters', (
    tester,
  ) async {
    const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0088_BASELINE');
    _configure(tester, size: const Size(400, 600), highQuality: true);
    configureArtworkMemoryClass(lowRamAndroid: true);
    try {
      expect(
        PaintingBinding.instance.imageCache.maximumSizeBytes,
        96 * 1024 * 1024,
      );
      await _seedDecodedPoster(_url, width: 384);
      await tester.pumpWidget(_app(_card()));
      final mountedPoster = tester.widget<FallbackPosterImage>(
        find.byType(FallbackPosterImage),
      );
      expect(mountedPoster.memCacheWidth, 384);
      expect(mountedPoster.queueStaticPosterDecode, !baseline);
      _expectImagePath(tester, queued: !baseline, decodeWidth: 384);
    } finally {
      configureArtworkMemoryClass(lowRamAndroid: false);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  late Directory directory;
  late PathProviderPlatform originalPaths;

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('queued_poster_scope_');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    // The production cache initializes storage eagerly, outside widget fake time.
    await posterCacheManager.config.repo.open();
    await posterCacheManager.config.repo.close();
    await posterCacheManager.config.fileSystem.createFile('initialization');
  });

  tearDownAll(() async {
    await posterCacheManager.dispose();
    PathProviderPlatform.instance = originalPaths;
    await directory.delete(recursive: true);
  });

  testWidgets(
    'failed poster rebuilds keep one pending retry for the same URL',
    (tester) async {
      _configure(tester);
      const url = 'https://fixture.invalid/retry-paint.png';
      final encoded = CachedNetworkImageProvider(
        url,
        cacheManager: posterCacheManager,
      );
      final frame = Completer<ImageInfo>();
      PaintingBinding.instance.imageCache.putIfAbsent(
        encoded,
        () => OneFrameImageStreamCompleter(frame.future),
        onError: (exception, stack) {},
      );
      final revision = ValueNotifier<int>(0);
      addTearDown(revision.dispose);
      await tester.pumpWidget(
        _app(
          ValueListenableBuilder<int>(
            valueListenable: revision,
            builder: (_, value, _) => FallbackPosterImage(
              imageUrl: url,
              malId: null,
              width: 100,
              height: 100,
              placeholder: (_) => const SizedBox.shrink(),
              errorWidget: (_) => Text('Failed tile $value'),
            ),
          ),
        ),
      );
      frame.completeError(StateError('fixture no media'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.text('Failed tile 0'), findsOneWidget);
      debugPrint('ARTWORK_0048_REPAINT_BEGIN');
      for (var i = 1; i <= 8; i++) {
        revision.value = i;
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.text('Failed tile $i'), findsOneWidget);
      }
      debugPrint('ARTWORK_0048_REPAINT_END');
      expect(find.byKey(const ValueKey<String>('$url#0')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('successful fallback retains its mounted image past the retired primary retry', (tester) async {
    _configure(tester);
    artworkFallbackEnabled.value = true;
    const primary = 'https://fixture.invalid/retired-primary.png';
    const fallback = 'https://fixture.invalid/healthy-fallback.png';
    final failure = _pendingPosterFailure(primary);
    await _seedDecodedPoster(fallback);
    final lookup = _RetryArtwork();
    final source = ValueNotifier(primary);
    addTearDown(source.dispose);
    await tester.pumpWidget(_retryPosterApp(lookup, source));
    await _showPosterFailure(tester, failure);
    expect(lookup.lookups, 1);
    lookup.result.complete(fallback);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    final art = find.byKey(const ValueKey<String>('$fallback#0'));
    expect(art, findsOneWidget);
    final mounted = tester.element(art);
    expect(find.byWidgetPredicate((w) => w is RawImage && w.image != null), findsWidgets);
    await tester.pump(const Duration(seconds: 2));
    expect(art, findsOneWidget);
    expect(tester.element(art), same(mounted));
    expect(find.byKey(const ValueKey<String>('$fallback#1')), findsNothing);
    expect(find.text('Failed artwork fixture'), findsNothing);
    expect(lookup.lookups, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('disabling and re-enabling fallback retires its old failed-source timer', (tester) async {
    _configure(tester);
    artworkFallbackEnabled.value = true;
    const primary = 'https://fixture.invalid/healthy-catalog.png';
    const fallback = 'https://fixture.invalid/retired-alternate.png';
    final failure = _pendingPosterFailure(fallback);
    await _seedDecodedPoster(primary);
    final lookup = _RetryArtwork(cachedResolution: fallback);
    final source = ValueNotifier(primary);
    addTearDown(source.dispose);
    await tester.pumpWidget(_retryPosterApp(lookup, source));
    await _showPosterFailure(tester, failure);
    artworkFallbackEnabled.value = false;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    final primaryArt = find.byKey(const ValueKey<String>('$primary#0'));
    expect(primaryArt, findsOneWidget);
    final primaryElement = tester.element(primaryArt);
    await tester.pump(const Duration(seconds: 2));
    expect(primaryArt, findsOneWidget);
    expect(tester.element(primaryArt), same(primaryElement));
    // The alternate can become healthy again without reviving its old timer.
    PaintingBinding.instance.imageCache.evict(CachedNetworkImageProvider(fallback, cacheManager: posterCacheManager));
    await _seedDecodedPoster(fallback);
    artworkFallbackEnabled.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    final fallbackArt = find.byKey(const ValueKey<String>('$fallback#0'));
    expect(fallbackArt, findsOneWidget);
    final fallbackElement = tester.element(fallbackArt);
    await tester.pump(const Duration(seconds: 2));
    expect(fallbackArt, findsOneWidget);
    expect(tester.element(fallbackArt), same(fallbackElement));
    expect(find.text('Failed artwork fixture'), findsNothing);
    expect(lookup.lookups, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('recycled poster ignores both the delayed old lookup and its retry', (tester) async {
    _configure(tester);
    artworkFallbackEnabled.value = true;
    const primary = 'https://fixture.invalid/recycled-primary.png';
    const replacement = 'https://fixture.invalid/recycled-replacement.png';
    const late = 'https://fixture.invalid/recycled-late.png';
    final failure = _pendingPosterFailure(primary);
    await _seedDecodedPoster(replacement);
    await _seedDecodedPoster(late);
    final lookup = _RetryArtwork();
    final source = ValueNotifier(primary);
    addTearDown(source.dispose);
    await tester.pumpWidget(_retryPosterApp(lookup, source));
    await _showPosterFailure(tester, failure);
    expect(lookup.lookups, 1);
    source.value = replacement;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    final art = find.byKey(const ValueKey<String>('$replacement#0'));
    expect(art, findsOneWidget);
    final mounted = tester.element(art);
    lookup.result.complete(late);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(art, findsOneWidget);
    expect(tester.element(art), same(mounted));
    expect(find.byKey(const ValueKey<String>('$late#0')), findsNothing);
    expect(find.text('Failed artwork fixture'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('same-URL fallback retains the normal 1.2 second retry', (tester) async {
    _configure(tester);
    artworkFallbackEnabled.value = true;
    const url = 'https://fixture.invalid/same-retry-source.png';
    final failure = _pendingPosterFailure(url);
    final lookup = _RetryArtwork();
    final source = ValueNotifier(url);
    addTearDown(source.dispose);
    await tester.pumpWidget(_retryPosterApp(lookup, source));
    await _showPosterFailure(tester, failure);
    lookup.result.complete(url);
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('$url#0')), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 900));
    expect(find.byKey(const ValueKey<String>('$url#0')), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const ValueKey<String>('$url#1')), findsOneWidget);
    expect(lookup.lookups, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    // Let any real cache-manager disk task settle; the widget already removed
    // its retry timer. Widget tests' HTTP override never fetches real network.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await tester.pump(const Duration(seconds: 11));
    expect(tester.takeException(), isNull);
  });

  testWidgets('unchanged poster rows retain equal providers and frames', (
    tester,
  ) async {
    const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0068_BASELINE');
    _configure(tester);
    final urls = List.generate(
      12,
      (i) => 'https://fixture.invalid/poster-68-$i.png',
    );
    for (final url in urls) {
      await _seedDecodedPoster(url, width: 240);
    }
    final revision = ValueNotifier<int>(0);
    addTearDown(revision.dispose);
    final instances = Set<CachedNetworkImageProvider>.identity();
    final baselineKeys = <Object>[];
    Future<void> read() async {
      final octos = tester
          .widgetList<OctoImage>(find.byType(OctoImage))
          .toList();
      expect(octos, hasLength(12));
      for (var i = 0; i < octos.length; i++) {
        final image = octos[i];
        final source = _source(image);
        expect(source.url, urls[i]);
        expect(source, isA<QueuedPosterImageProvider>());
        expect((source as QueuedPosterImageProvider).reportProgress, isFalse);
        instances.add(source);
        final key = await image.image.obtainKey(ImageConfiguration.empty);
        if (revision.value == 0) {
          baselineKeys.add(key);
        } else {
          expect(key, baselineKeys[i]);
        }
      }
      final frames = tester.widgetList<RawImage>(find.byType(RawImage));
      expect(frames.map((f) => (f.image?.width, f.image?.height)), [
        for (var i = 0; i < 12; i++) (2, 3),
      ]);
    }

    await tester.pumpWidget(
      _app(
        ValueListenableBuilder<int>(
          valueListenable: revision,
          builder: (_, value, _) => Wrap(
            children: [
              for (final url in urls)
                FallbackPosterImage(
                  key: ValueKey(url),
                  imageUrl: url,
                  malId: null,
                  width: 72,
                  height: 105,
                  queueStaticPosterDecode: true,
                  memCacheWidth: 240,
                  placeholder: (_) => const SizedBox.shrink(),
                  errorWidget: (_) => Text('Failed tile $value'),
                ),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 150));
    await read();
    for (var i = 1; i < 5; i++) {
      revision.value = i;
      await tester.pump(const Duration(milliseconds: 16));
      await read();
    }
    expect(instances.length, baseline ? 60 : 12);
    debugPrint('ARTWORK_0068_PROVIDERS ${instances.length}');
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('standard desktop cards use the queued resized provider', (
    tester,
  ) async {
    _configure(tester);
    await _seedDecodedPoster(_url, width: 400);
    await tester.pumpWidget(_app(_card()));

    final poster = tester.widget<FallbackPosterImage>(
      find.byType(FallbackPosterImage),
    );
    expect(poster.queueStaticPosterDecode, isTrue);
    expect(poster.memCacheWidth, 400);
    _expectImagePath(tester, queued: true, decodeWidth: 400);
    expect(tester.getSize(find.byType(MultimediaCard)).width, 200);
    final title = tester.widget<Text>(find.text('Poster title'));
    expect(title.textDirection, TextDirection.ltr);
  }, variant: TargetPlatformVariant.desktop());

  testWidgets(
    'high-quality desktop cards resize without changing the source or queue',
    (tester) async {
      _configure(tester, highQuality: true);
      await _seedDecodedPoster(_url, width: 512);
      await tester.pumpWidget(_app(_card()));

      final poster = tester.widget<FallbackPosterImage>(
        find.byType(FallbackPosterImage),
      );
      expect(poster.queueStaticPosterDecode, isFalse);
      expect(poster.memCacheWidth, 512);
      _expectImagePath(tester, queued: false, quiet: defaultTargetPlatform != TargetPlatform.windows, decodeWidth: 512);
    },
    variant: TargetPlatformVariant.desktop(),
  );

  testWidgets(
    'standard handset cards keep the original resized key via quiet native disk',
    (tester) async {
      _configure(tester, size: const Size(400, 600));
      await _seedDecodedPoster(_url, width: 260);
      await tester.pumpWidget(_app(_card()));

      final poster = tester.widget<FallbackPosterImage>(
        find.byType(FallbackPosterImage),
      );
      expect(poster.queueStaticPosterDecode, isFalse);
      expect(poster.memCacheWidth, 260);
      _expectImagePath(tester, queued: false, quiet: true, decodeWidth: 260);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('a desktop-sized Android window does not opt into the queue', (
    tester,
  ) async {
    _configure(tester);
    await _seedDecodedPoster(_url, width: 400);
    await tester.pumpWidget(_app(_card()));
    _expectImagePath(tester, queued: false, quiet: true, decodeWidth: 400);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('changing artwork quality switches the mounted card path', (
    tester,
  ) async {
    _configure(tester);
    await _seedDecodedPoster(_url, width: 400);
    await _seedDecodedPoster(_url, width: 512);
    await tester.pumpWidget(_app(_card()));
    _expectImagePath(tester, queued: true, decodeWidth: 400);

    highQualityArtwork.value = true;
    await tester.pump();
    _expectImagePath(tester, queued: false, quiet: true, decodeWidth: 512);

    highQualityArtwork.value = false;
    await tester.pump();
    _expectImagePath(tester, queued: true, decodeWidth: 400);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a non-card banner remains opt-out even with a decode width', (
    tester,
  ) async {
    _configure(tester);
    await _seedDecodedPoster(_url, width: 400);
    await tester.pumpWidget(
      _app(
        FallbackPosterImage(
          imageUrl: _url,
          malId: null,
          preferBanner: true,
          memCacheWidth: 400,
          width: double.infinity,
          height: double.infinity,
          placeholder: (_) => const SizedBox(),
          errorWidget: (_) => const Text('image error'),
        ),
      ),
    );
    _expectImagePath(tester, queued: false, decodeWidth: 400);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  for (final queued in <bool>[false, true]) {
    testWidgets('queue=$queued preserves explicit image options and URL keys', (
      tester,
    ) async {
      _configure(tester);
      for (final url in [_url, _replacementUrl]) {
        await _seedDecodedPoster(url, width: 240);
      }
      Widget poster(String url) => FallbackPosterImage(
        imageUrl: url,
        malId: null,
        queueStaticPosterDecode: queued,
        width: 120,
        height: 80,
        memCacheWidth: 240,
        fit: BoxFit.contain,
        alignment: Alignment.topRight,
        filterQuality: FilterQuality.high,
        fadeInDuration: const Duration(milliseconds: 175),
        placeholder: (_) => const SizedBox(),
        errorWidget: (_) => const Text('image error'),
      );

      for (final url in [_url, _replacementUrl]) {
        await tester.pumpWidget(_app(poster(url)));
        final octo = tester.widget<OctoImage>(find.byType(OctoImage));
        expect(_source(octo) is QueuedPosterImageProvider, queued);
        expect(_source(octo).url, url);
        expect(_source(octo).cacheManager, same(posterCacheManager));
        expect(find.byKey(ValueKey<String>('$url#0')), findsOneWidget);
        expect(octo.fadeInDuration, const Duration(milliseconds: 175));
        expect(octo.fadeOutDuration, Duration.zero);
        expect(octo.gaplessPlayback, isTrue);
        expect((octo.image as ResizeImage).width, 240);
        final image = tester.widget<Image>(find.byType(Image));
        expect(image.width, 120);
        expect(image.height, 80);
        expect(image.fit, BoxFit.contain);
        expect(image.alignment, Alignment.topRight);
        expect(image.filterQuality, FilterQuality.high);
        expect(image.matchTextDirection, isFalse);
        expect(tester.getSize(find.byType(RawImage)), const Size(120, 80));
        expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
        expect(find.text('image error'), findsNothing);
        expect(tester.takeException(), isNull);
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  }
}
