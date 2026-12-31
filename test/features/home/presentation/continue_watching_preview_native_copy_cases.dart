part of 'continue_watching_flight_test.dart';

const _stockResumePreviewCopy = bool.fromEnvironment('STOCK_RESUME_PREVIEW_COPY');

class _PreviewPaths extends PathProviderPlatform {
  _PreviewPaths(this.root);
  final String root;
  @override Future<String?> getTemporaryPath() async => root;
  @override Future<String?> getApplicationSupportPath() async => root;
  @override Future<String?> getApplicationDocumentsPath() async => root;
}

class _PreviewMeasuredFile implements package_file.File {
  _PreviewMeasuredFile(this.delegate, this.encoded);
  final package_file.File delegate;
  final Uint8List encoded;
  int reads = 0, bytes = 0;
  @override String get path => delegate.path;
  @override package_file.FileSystem get fileSystem => delegate.fileSystem;
  @override Future<Uint8List> readAsBytes() async {
    reads++;
    final data = await delegate.readAsBytes();
    bytes += data.length;
    return data;
  }
  @override dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PreviewFiles extends BaseCacheManager with ImageCacheManager {
  final files = <String, _PreviewMeasuredFile>{};
  final gates = <String, Completer<void>>{};
  final requests = <({String url, String? key, Map<String, String>? headers, bool progress})>[];
  int count(String url) => requests.where((entry) => entry.url == url).length;
  @override Stream<FileResponse> getFileStream(String url, {String? key, Map<String, String>? headers, bool withProgress = false}) async* {
    requests.add((url: url, key: key, headers: headers, progress: withProgress));
    await gates[url]?.future;
    final file = files[url];
    if (file == null) throw const HttpException('fixture unavailable');
    yield FileInfo(file, FileSource.Cache, DateTime(2099), url);
  }
  @override dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Uint8List _previewJpeg(int seed) {
  const width = 960, height = 540;
  final rgba = Uint8List(width * height * 4);
  var value = seed;
  for (var i = 0; i < rgba.length; i += 4) {
    value = (value * 1664525 + 1013904223) & 0xffffffff;
    rgba[i] = value >> 24; rgba[i + 1] = value >> 16; rgba[i + 2] = value >> 8; rgba[i + 3] = 255;
  }
  return fixture_image.encodeJpg(fixture_image.Image.fromBytes(width: width, height: height, bytes: rgba.buffer, order: fixture_image.ChannelOrder.rgba), quality: 93);
}

Future<Uint8List> _previewRgba(ui.Image image) async => Uint8List.sublistView((await image.toByteData(format: ui.ImageByteFormat.rawRgba))!);
CachedNetworkImageProvider? _previewNetwork(Widget w) {
  if (w is! OctoImage) return null;
  final resized = w.image;
  final source = resized is ResizeImage ? resized.imageProvider : resized;
  return source is CachedNetworkImageProvider ? source : null;
}

Future<void> _waitPreview(WidgetTester t, bool Function() ready, String stage, [String Function()? diagnostics]) async {
  for (var i = 0; i < 260 && !ready(); i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8)));
    await t.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue, reason: '$stage; ${diagnostics?.call() ?? ''}');
}

void continueWatchingPreviewNativeCopyCases() {
  // Keep the suite's real manager alive outside widget fake time and leave
  // its temp directory available for the existing flight/capture fixtures.
  late Directory folder;
  late PathProviderPlatform originalPaths;
  late BaseCacheManager originalManager;
  setUpAll(() async {
    folder = await Directory.systemTemp.createTemp('resume-preview-copies-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _PreviewPaths(folder.path);
    originalManager = CachedNetworkImageProvider.defaultCacheManager;
    await originalManager.getFileFromCache('c38-preview-manager-init');
  });
  tearDownAll(() async {
    CachedNetworkImageProvider.defaultCacheManager = originalManager;
    PathProviderPlatform.instance = originalPaths;
    await folder.delete(recursive: true);
  });
  group('Bounded Continue Watching preview native file copies', () {
    for (final (platform, tv, full) in const [
      (TargetPlatform.android, false, false),
      (TargetPlatform.iOS, false, false),
      (TargetPlatform.android, true, false),
      (TargetPlatform.windows, false, false),
      (TargetPlatform.android, false, true),
    ]) {
      testWidgets('C38 actual resume preview disk copies ($platform tv=$tv full=$full)', (t) async {
        final tag = '${platform.name}-${tv ? 'tv' : full ? 'full' : 'bounded'}';
        final viewport = tv || platform == TargetPlatform.windows ? const Size(1280, 720) : _phone;
        final dpr = full ? 5.0 : 1.0;
        final files = _PreviewFiles();
        String url(String leaf) => 'https://resume-preview-copy.invalid/$tag/$leaf.jpg';
        final still = url('still'), banner = url('banner'), poster = url('poster');
        final badStill = url('bad-still'), badBanner = url('bad-banner'), missing = url('missing');
        final encoded = <String, Uint8List>{
          still: _previewJpeg(45), banner: _previewJpeg(46), poster: _previewJpeg(47),
          badStill: Uint8List.fromList([1, 2, 3, 4]), badBanner: Uint8List.fromList([5, 6, 7, 8]),
        };
        await t.runAsync(() async {
          for (final entry in encoded.entries) {
            final name = Uri.parse(entry.key).pathSegments.last;
            final file = const LocalFileSystem().file('${folder.path}/$tag-$name');
            await file.writeAsBytes(entry.value, flush: true);
            files.files[entry.key] = _PreviewMeasuredFile(file, entry.value);
          }
        });
        CachedNetworkImageProvider.defaultCacheManager = files;
        final oldQuality = highQualityArtwork.value;
        final oldRam = artworkUsesLowRamAndroid;
        final cache = PaintingBinding.instance.imageCache;
        final oldCount = cache.maximumSize, oldBytes = cache.maximumSizeBytes;
        highQualityArtwork.value = true;
        configureArtworkMemoryClass(lowRamAndroid: platform == TargetPlatform.android);
        cache..clear()..clearLiveImages();
        final haptics = recordHapticVibrations();
        final screen = find.byKey(_screen);
        final preview = find.byKey(const ValueKey('continue-watching-preview'));
        final art = find.byKey(const ValueKey('continue-preview-episode-art'));
        final menu = find.byKey(const ValueKey('continue-preview-actions'));
        HistoryItem entry({required String stillUrl, required String bannerUrl}) => HistoryItem(
          item: MultimediaItem(title: _title, url: _target.item.url, posterUrl: poster, bannerUrl: bannerUrl, provider: animeWitcherNativeProviderId, contentType: MultimediaContentType.anime),
          position: 20, duration: 100, timestamp: 20, episode: 9, season: 1,
          lastEpisodeUrl: _target.lastEpisodeUrl, episodeServerName: 'الحلقة 9', episodePosterUrl: stillUrl,
        );
        final initial = entry(stillUrl: still, bannerUrl: banner);
        final journey = _Journey([initial]);
        Finder rail() => find.byWidgetPredicate((w) => w is ContinueWatchingCard && w.historyItem.item.url == initial.item.url, skipOffstage: false);
        Finder leaf(Finder owner, String target) => find.descendant(of: owner, matching: find.byWidgetPredicate((w) => _previewNetwork(w)?.url == target));
        Finder raw(Finder owner) => find.descendant(of: owner, matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null));
        (int, int, int) counts(String target) => (files.count(target), files.files[target]?.reads ?? 0, files.files[target]?.bytes ?? 0);
        String diag() => 'preview=${preview.evaluate().length} rail=${rail().evaluate().length} requests=${files.requests.map((r) => Uri.parse(r.url).pathSegments.last).toList()}';
        int? budget(double logicalWidth) => artworkDisplayDecodeWidth(paintedWidth: logicalWidth, devicePixelRatio: dpr, highQuality: highQualityArtwork.value, sizeHighQualityToDisplay: true);
        bool nativePreview(int? width) => !_stockResumePreviewCopy && platform != TargetPlatform.windows && width != null;
        int? railBudget() => budget(t.widget<ContinueWatchingCard>(rail()).width);
        int? previewBudget() => budget(t.getSize(art).width);
        Future<void> waitFor(Finder owner, String target, int? width, String stage) => _waitPreview(t, () {
          final photo = raw(leaf(owner, target));
          if (photo.evaluate().length != 1) return false;
          final widget = t.widget<OctoImage>(leaf(owner, target));
          final actualWidth = widget.image is ResizeImage ? (widget.image as ResizeImage).width : null;
          final expectedWidth = (width ?? 960).clamp(0, 960);
          return actualWidth == width && t.widget<RawImage>(photo).image?.width == expectedWidth;
        }, '$tag $stage', diag);
        Future<void> settle() async { await t.pump(const Duration(seconds: 2)); await t.pump(); }
        Future<String> paint(String phase) async {
          final boundary = t.renderObject<RenderRepaintBoundary>(screen);
          final hash = (await t.runAsync(() async {
            final image = await boundary.toImage(pixelRatio: 1);
            try { return sha256.convert(await _previewRgba(image)).toString(); }
            finally { image.dispose(); }
          }))!;
          debugPrintSynchronously('C38_PREVIEW_FRAME $tag $phase $hash');
          return hash;
        }
        void assertLeaf(OctoImage widget, String target, int? width, bool native) {
          final source = _previewNetwork(widget)!;
          final stock = CachedNetworkImageProvider(target);
          expect(source, stock); expect(stock, source); expect(source.hashCode, stock.hashCode);
          expect(source.cacheManager, isNull); expect(source.cacheKey, isNull); expect(source.headers, isNull);
          expect(source.maxWidth, isNull); expect(source.maxHeight, isNull);
          expect(source is QueuedPosterImageProvider, native);
          if (source is QueuedPosterImageProvider) expect(source.reportProgress, isTrue);
          expect(widget.image is ResizeImage ? (widget.image as ResizeImage).width : null, width);
          expect(widget.fit, BoxFit.cover); expect(widget.filterQuality, FilterQuality.medium);
          expect(widget.alignment, Alignment.center);
          expect(widget.fadeInDuration, const Duration(milliseconds: 500));
          expect(widget.fadeOutDuration, const Duration(milliseconds: 1000));
          expect(widget.fadeInCurve, Curves.easeIn); expect(widget.fadeOutCurve, Curves.easeOut);
          expect(widget.gaplessPlayback, isFalse); expect(widget.placeholderBuilder, isNotNull); expect(widget.progressIndicatorBuilder, isNull);
        }
        Future<String> verify(Finder owner, String target, int? width, bool native, String phase) async {
          await waitFor(owner, target, width, phase);
          final mounted = t.widget<OctoImage>(leaf(owner, target));
          assertLeaf(mounted, target, width, native);
          final actualKey = await mounted.image.obtainKey(ImageConfiguration.empty);
          final key = await ResizeImage.resizeIfNeeded(width, null, CachedNetworkImageProvider(target)).obtainKey(ImageConfiguration.empty);
          expect(actualKey, key); expect(actualKey.hashCode, key.hashCode); expect(cache.statusForKey(key).keepAlive, isTrue);
          final image = t.widget<RawImage>(raw(leaf(owner, target))).image!;
          final witness = (await t.runAsync(() async {
            final codec = await ui.instantiateImageCodec(encoded[target]!, targetWidth: width, allowUpscaling: false);
            final expected = (await codec.getNextFrame()).image;
            try {
              final rgba = await _previewRgba(image);
              return (equal: listEquals(rgba, await _previewRgba(expected)), dimensions: (expected.width, expected.height), hash: sha256.convert(rgba).toString());
            } finally { expected.dispose(); codec.dispose(); }
          }))!;
          expect((image.width, image.height), witness.dimensions); expect(witness.equal, isTrue);
          if (owner == art) expect(t.getSize(raw(leaf(owner, target))), t.getSize(art));
          final (requests, reads, bytes) = counts(target);
          debugPrintSynchronously('C38_PREVIEW_COPY $tag $phase $target budget=$width decoded=${image.width}x${image.height} requests=$requests reads=$reads bytes=$bytes rgba=${witness.hash}');
          return witness.hash;
        }
        void assertDelta(String target, (int, int, int) before, {required int calls, required int copies}) {
          final (requests, reads, bytes) = counts(target);
          expect(requests - before.$1, calls, reason: '$tag $target cache stream admissions');
          expect(reads - before.$2, copies, reason: '$tag $target Dart encoded-file reads');
          expect(bytes - before.$3, copies * (encoded[target]?.length ?? 0));
        }
        void returned() {
          expect(preview, findsNothing);
          expect(t.renderObject<RenderOpacity>(_face(_title)).opacity, 1);
          final bounds = t.getRect(_face(_title));
          final visible = bounds.intersect(Offset.zero & viewport);
          expect(visible.isEmpty, isFalse);
          expect(_face(_title).hitTestable(at: Alignment((visible.center.dx - bounds.center.dx) / (bounds.width / 2), (visible.center.dy - bounds.center.dy) / (bounds.height / 2))), findsOneWidget);
        }
        var openCount = 0;
        Future<void> open() async {
          final before = haptics.length;
          if (tv) {
            final wrapper = find.descendant(of: rail(), matching: find.byType(CardsWrapper));
            expect(wrapper, findsOneWidget);
            final focus = find.descendant(of: wrapper, matching: find.byWidgetPredicate((w) => w is Focus && w.focusNode != null && w.onKeyEvent != null));
            expect(focus, findsOneWidget);
            final node = t.widget<Focus>(focus).focusNode!;
            node.requestFocus();
            await t.pumpAndSettle();
            expect(node.hasFocus, isTrue);
            await t.sendKeyDownEvent(LogicalKeyboardKey.select, platform: 'android');
            expect(preview, findsNothing);
            await t.sendKeyRepeatEvent(LogicalKeyboardKey.select, platform: 'android');
            await t.pumpAndSettle();
            await t.sendKeyRepeatEvent(LogicalKeyboardKey.select, platform: 'android');
            await t.sendKeyUpEvent(LogicalKeyboardKey.select, platform: 'android');
            await t.pumpAndSettle();
            expect(haptics, hasLength(before));
          } else {
            final visible = t.getRect(_face(_title)).intersect(Offset.zero & viewport);
            await t.longPressAt(visible.center);
            await t.pumpAndSettle();
            expect(haptics.length - before, platform == TargetPlatform.windows ? 0 : 1);
            if (platform != TargetPlatform.windows) expect(haptics.last, nativeLongPressImpact);
          }
          openCount++;
          expect(preview, findsOneWidget);
          expect(find.byKey(const ValueKey('fixture-resume-details')), findsNothing);
          expect(find.byType(EpisodeWatchPage), findsNothing);
          final imageRect = t.getRect(art), menuRect = t.getRect(menu);
          expect(imageRect.width, greaterThan(t.widget<ContinueWatchingCard>(rail()).width));
          expect(menuRect.top, closeTo(imageRect.bottom + 10, .1));
          expect(menuRect.bottom, lessThan(viewport.height));
          expect(menuRect.right, closeTo(imageRect.right, .1));
          expect(menuRect.width, lessThan(imageRect.width));
          expect(find.descendant(of: menu, matching: find.text('عرض التفاصيل')).hitTestable(), findsOneWidget);
        }
        Future<void> dismiss() async {
          await t.tapAt(const Offset(2, 2));
          await t.pumpAndSettle();
          returned();
        }
        bool railNative() => platform != TargetPlatform.windows && railBudget() != null;
        try {
          await journey.mount(t, platform: platform, viewport: viewport, dpr: dpr, device: DeviceProfile(isTv: tv, isDesktopOS: platform == TargetPlatform.windows));
          expect(preview, findsNothing);
          await verify(rail(), still, railBudget(), railNative(), 'rail-initial');
          await settle();
          expect(files.requests.map((entry) => entry.url), [still]);
          final first = counts(still);
          expect(first.$1, 1);
          final gate = files.gates[still] = Completer<void>();
          await open();
          final width = previewBudget();
          expect(width == null, full);
          expect(width, isNot(railBudget()));
          await _waitPreview(t, () => files.count(still) == first.$1 + 1 && leaf(art, still).evaluate().length == 1, '$tag held preview admission', diag);
          assertLeaf(t.widget<OctoImage>(leaf(art, still)), still, width, nativePreview(width));
          expect(raw(art), findsNothing);
          expect(counts(still).$2, first.$2);
          expect(files.count(banner), 0); expect(files.count(poster), 0);
          await paint('held');
          gate.complete();
          final primaryHash = await verify(art, still, width, nativePreview(width), 'preview-cold');
          await settle();
          assertDelta(still, first, calls: 1, copies: nativePreview(width) ? 0 : 1);
          await paint('primary');
          final warm = counts(still);
          await dismiss();
          await verify(rail(), still, railBudget(), railNative(), 'rail-return');
          await paint('returned');
          await open();
          expect(await verify(art, still, previewBudget(), nativePreview(previewBudget()), 'preview-warm'), primaryHash);
          await settle();
          expect(counts(still), warm);
          await paint('warm');
          // The enlarged real preview still hands off directly to Details,
          // then the returning CardFlight rejoins the original shelf slot.
          final flightWidth = t.getSize(art).width;
          await t.tap(find.descendant(of: menu, matching: find.text('عرض التفاصيل')));
          await t.idle(); await t.pump(); await t.pump(const Duration(milliseconds: 35));
          final details = find.byKey(const ValueKey('fixture-resume-details'));
          expect(details, findsOneWidget);
          expect(CardFlight.isFlightRoute(ModalRoute.of(t.element(details))), isTrue);
          expect(_clip(t)?.width, greaterThanOrEqualTo(flightWidth - 1));
          await t.pumpAndSettle();
          expect(preview, findsNothing);
          GoRouter.of(t.element(details)).pop();
          await t.pump(); await t.pump(const Duration(milliseconds: 100));
          expect(_clip(t), isNotNull);
          await t.pumpAndSettle();
          returned(); expect(counts(still), warm);

          if (!full) {
            highQualityArtwork.value = false;
            await t.pump();
            await verify(rail(), still, railBudget(), railNative(), 'rail-standard');
            await settle();
            final standard = counts(still);
            await open();
            expect(previewBudget(), isNot(width));
            await verify(art, still, previewBudget(), nativePreview(previewBudget()), 'preview-standard');
            await settle();
            assertDelta(still, standard, calls: 1, copies: nativePreview(previewBudget()) ? 0 : 1);
            await paint('standard');
            await dismiss();
            highQualityArtwork.value = true;
            await t.pump();
            await verify(rail(), still, railBudget(), railNative(), 'rail-hq-return');
            await settle();
            final restored = counts(still);
            await open();
            expect(await verify(art, still, previewBudget(), nativePreview(previewBudget()), 'preview-hq-return'), primaryHash);
            await settle(); expect(counts(still), restored); await paint('hq-return'); await dismiss();
          }

          // The same mounted shelf identity receives an exact new still URL.
          // Exercise the full recursive chain independently in the preview.
          Future<void> fallback({required String episodeUrl, required String bannerUrl, required String target, required List<String> order, required String phase}) async {
            journey.feed.publish([entry(stillUrl: episodeUrl, bannerUrl: bannerUrl)]);
            await t.pump();
            await verify(rail(), target, railBudget(), railNative(), '$phase rail');
            await settle();
            final before = {for (final item in order) item: counts(item)};
            final requestStart = files.requests.length;
            await open();
            expect(previewBudget(), width);
            await verify(art, target, width, nativePreview(width), '$phase preview');
            await settle();
            expect(files.requests.skip(requestStart).map((entry) => entry.url), order);
            for (final item in order) {
              assertDelta(item, before[item]!, calls: 1, copies: nativePreview(width) || item == missing ? 0 : 1);
              final (requestCount, reads, bytes) = counts(item);
              debugPrintSynchronously('C38_PREVIEW_FALLBACK $tag $phase $item requests=$requestCount reads=$reads bytes=$bytes');
            }
            expect(raw(leaf(art, target)), findsOneWidget);
            await paint(phase);
            await dismiss();
          }
          await fallback(episodeUrl: badStill, bannerUrl: banner, target: banner, order: [badStill, banner], phase: 'bad-still-banner');
          await fallback(episodeUrl: missing, bannerUrl: badBanner, target: poster, order: [missing, badBanner, poster], phase: 'missing-still-bad-banner-poster');
          expect(files.requests.every((r) => r.key == null && r.headers == null && r.progress), isTrue);
          expect(files.requests.map((entry) => entry.url).toSet(), {still, banner, poster, badStill, badBanner, missing});
          expect(openCount, full ? 4 : 6);
          expect(t.takeException(), isNull);
          debugPrintSynchronously('C38_PREVIEW_LIFECYCLE $tag opens=$openCount tv=$tv haptics=${haptics.length} sourceReturned=true');
        } finally {
          for (final gate in files.gates.values) { if (!gate.isCompleted) gate.complete(); }
          await t.pumpWidget(const SizedBox.shrink()); await t.pump();
          CachedNetworkImageProvider.defaultCacheManager = originalManager;
          highQualityArtwork.value = oldQuality;
          configureArtworkMemoryClass(lowRamAndroid: oldRam);
          cache..clear()..clearLiveImages()..maximumSize = oldCount..maximumSizeBytes = oldBytes;
          t.view.reset();
        }
      }, variant: TargetPlatformVariant.only(platform), timeout: const Timeout(Duration(seconds: 100)));
    }
  });
}
