part of 'downloads_tab_test.dart';

const _stockCompletedEpisodeCopy = bool.fromEnvironment(
  'STOCK_COMPLETED_EPISODE_DISK_COPY',
);

Uint8List _completedStill(int seed) {
  const width = 960, height = 540;
  final rgba = Uint8List(width * height * 4);
  var value = seed;
  for (var i = 0; i < rgba.length; i += 4) {
    value = (value * 1664525 + 1013904223) & 0xffffffff;
    rgba[i] = value >> 24;
    rgba[i + 1] = value >> 16;
    rgba[i + 2] = value >> 8;
    rgba[i + 3] = 255;
  }
  return artwork_image.encodeJpg(
    artwork_image.Image.fromBytes(
      width: width, height: height, bytes: rgba.buffer,
      order: artwork_image.ChannelOrder.rgba,
    ),
    quality: 93,
  );
}

void _assertCompletedStill(WidgetTester t, Finder leaf, String url, int? width, bool native) {
  final widget = t.widget<OctoImage>(leaf);
  final image = widget.image;
  final provider = (image is ResizeImage ? image.imageProvider : image) as CachedNetworkImageProvider;
  final stock = CachedNetworkImageProvider(url);
  expect(provider, stock);
  expect(stock, provider);
  expect(provider.hashCode, stock.hashCode);
  expect(provider.cacheManager, isNull);
  expect(provider.cacheKey, isNull);
  expect(provider.headers, isNull);
  expect(provider.maxWidth, isNull);
  expect(provider.maxHeight, isNull);
  expect(provider is QueuedPosterImageProvider, native);
  if (provider is QueuedPosterImageProvider) expect(provider.reportProgress, isTrue);
  expect(image is ResizeImage ? image.width : null, width);
  expect(widget.fit, BoxFit.cover);
  expect(widget.alignment, Alignment.center);
  expect(widget.width, double.infinity);
  expect(widget.height, double.infinity);
  expect(widget.filterQuality, FilterQuality.medium);
  expect(widget.fadeInDuration, Duration.zero);
  expect(widget.fadeOutDuration, Duration.zero);
  expect(widget.gaplessPlayback, isTrue);
  expect(widget.placeholderBuilder, isNotNull);
  expect(widget.progressIndicatorBuilder, isNull);
}

void downloadsCompletedEpisodeNativeCopyCases() {
  group('Completed episode remote fallback buffer', () {
    setUpAll(() async {
      final fonts = FontLoader(AppTheme.appFontFamily);
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
        fonts.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
      }
      await fonts.load();
      await TestFonts.loadFamily('MaterialIcons', [TestFonts.materialFont('MaterialIcons-Regular.otf')]);
    });
    for (final (platform, full) in const [
      (TargetPlatform.android, false),
      (TargetPlatform.iOS, false),
      (TargetPlatform.windows, false),
      (TargetPlatform.android, true),
    ]) {
      testWidgets('Actual completed episode archive remote copies ($platform full=$full)', (t) async {
        final tag = '${platform.name}-${full ? 'full' : 'bounded'}';
        final root = ValueKey('completed-still-$tag');
        String url(String id) => 'https://completed-still.fixture.invalid/$tag/$id.jpg';
        final shared = url('shared'), cold = url('cold'), ownedRemote = url('owned-remote');
        final localError = url('local-error'), bad = url('bad'), replacement = url('replacement'), lateRemote = url('late');
        final encoded = <String, Uint8List>{
          shared: _completedStill(31), cold: _completedStill(32),
          ownedRemote: _completedStill(33), localError: _completedStill(34),
          replacement: _completedStill(35), lateRemote: _completedStill(36),
          bad: Uint8List.fromList([1, 2, 3, 4]),
        };
        final savedBytes = _completedStill(91);
        final lateBytes = _completedStill(92);
        final names = <String, String>{};
        final manager = DefaultCacheManager();
        expect(CachedNetworkImageProvider.defaultCacheManager, same(manager));
        final oldPaths = PathProviderPlatform.instance;
        final paths = _GatedEpisodeArtworkPaths(_artworkFixtureRoot.path);
        PathProviderPlatform.instance = paths;
        addTearDown(() => PathProviderPlatform.instance = oldPaths);
        String id(int i) => 'c37-$tag-$i';
        DownloadItem row(int i, String poster, {bool banner = false}) => _item(
          taskId: id(i), timestamp: i + 1, filename: 'still-$i.mp4',
          metaData: 'completed-still-tracking-$tag-$i',
          media: banner ? _blackTorch().copyWith(bannerUrl: poster) : _blackTorch(),
          episode: Episode(name: 'حلقة $i', url: 'completed-still-$tag-$i', episode: i + 1, posterUrl: banner ? null : poster),
        );
        final rows = <DownloadItem>[
          row(0, shared), row(1, shared), row(2, cold),
          row(3, ownedRemote), row(4, localError),
          row(5, bad), row(6, bad, banner: true),
        ];
        final lateRow = row(7, lateRemote);
        expect(collapseDuplicateDownloads(rows).visible.map((e) => e.id).toList(), rows.map((e) => e.id).toList());
        final files = (await t.runAsync(() async {
          for (final entry in encoded.entries) {
            await manager.putFile(entry.key, entry.value, fileExtension: 'jpg', maxAge: const Duration(hours: 1));
            names[entry.key] = (await manager.getFileFromCache(entry.key))!.file.path.split(Platform.pathSeparator).last;
          }
          Future<File> save(int index, Uint8List bytes) async {
            final file = (await downloadedEpisodeArtworkFile(id(index)))!;
            await file.parent.create(recursive: true);
            await file.writeAsBytes(bytes, flush: true);
            expect((await existingDownloadedEpisodeArtwork(id(index)))?.path, file.path);
            return file;
          }
          final corruptBytes = (await _episodeArtworkPng(const Color(0xffcf4128))).sublist(0, 8);
          return (owned: await save(3, savedBytes), corrupt: await save(4, corruptBytes), lateFile: await save(7, lateBytes));
        }))!;
        final oldFiles = manager.store.fileSystem;
        final gate = Completer<void>();
        final work = _QueueArtReads(oldFiles, names[bad]!, gate.future);
        manager.store.fileSystem = work;
        final oldQuality = highQualityArtwork.value;
        highQualityArtwork.value = true;
        t.view.physicalSize = const Size(860, 2560);
        t.view.devicePixelRatio = 2;
        final imageCache = PaintingBinding.instance.imageCache;
        imageCache..clear()..clearLiveImages();
        final dpr = full ? 14.0 : 2.0;
        int? budget() => artworkDisplayDecodeWidth(paintedWidth: 140, devicePixelRatio: dpr, highQuality: highQualityArtwork.value, sizeHighQualityToDisplay: true);
        bool native() => !_stockCompletedEpisodeCopy && platform != TargetPlatform.windows && budget() != null;
        Finder card(int i) => find.byKey(ValueKey(id(i)));
        Finder leaf(int i, String target) => find.descendant(of: card(i), matching: _queuePosterLeaf(target));
        Finder raw(int i) => _queueRawImage(card(i));
        ImageStream? badStream;
        ImageStreamListener? badListener;
        int opened(String target) => work.opened.where((name) => name == names[target]).length;
        int reads(String target) => work.reads[names[target]] ?? 0;
        int bytes(String target) => work.bytes[names[target]] ?? 0;
        (int, int, int) counts(String target) => (opened(target), reads(target), bytes(target));
        void expectCopies(String target, int coldDecodes) {
          expect(opened(target), greaterThanOrEqualTo(coldDecodes));
          expect(reads(target), native() ? 0 : coldDecodes, reason: '$tag $target actual encoded reads');
          expect(bytes(target), reads(target) * encoded[target]!.length);
        }
        String diag() => [for (final i in [...List.generate(rows.length, (i) => i), 7]) '$i:card=${card(i).evaluate().length},raw=${raw(i).evaluate().length}', for (final target in encoded.keys) '${Uri.parse(target).pathSegments.last}:${counts(target)}'].join(' ');
        Future<void> waitRaw(int i, String stage) => _waitQueueArt(t, () => raw(i).evaluate().length == 1 && t.widget<RawImage>(raw(i)).image?.width == math.min(budget() ?? 960, 960), stage: '$tag $stage row$i', diagnostics: diag);
        Future<String> verify(int i, Uint8List source, String phase, {String? target, File? local}) async {
          await waitRaw(i, phase);
          final frame = t.widget<RawImage>(raw(i)).image!;
          expect(t.getSize(raw(i)), const Size(140, 78.75));
          expect(t.widget<RawImage>(raw(i)).fit, BoxFit.cover);
          if (target != null) {
            final actualLeaf = leaf(i, target);
            expect(actualLeaf, findsOneWidget);
            _assertCompletedStill(t, actualLeaf, target, budget(), native());
            final actual = await t.widget<OctoImage>(actualLeaf).image.obtainKey(ImageConfiguration.empty);
            final expected = await ResizeImage.resizeIfNeeded(budget(), null, CachedNetworkImageProvider(target)).obtainKey(ImageConfiguration.empty);
            expect(actual, expected);
            expect(actual.hashCode, expected.hashCode);
            expect(imageCache.statusForKey(expected).keepAlive, isTrue);
          } else {
            final actual = t.widget<Image>(find.descendant(of: card(i), matching: find.byWidgetPredicate((w) {
              if (w is! Image) return false;
              final provider = w.image is ResizeImage ? (w.image as ResizeImage).imageProvider : w.image;
              return provider is FileImage && provider.file.path == local!.path;
            })));
            final key = await actual.image.obtainKey(ImageConfiguration.empty);
            expect(key, await downloadedArtworkImage(local!, budget()).obtainKey(ImageConfiguration.empty));
          }
          final witness = (await t.runAsync(() async {
            final codec = await ui.instantiateImageCodec(source, targetWidth: budget(), allowUpscaling: false);
            final expected = (await codec.getNextFrame()).image;
            try {
              final pixels = await _queueRgba(frame);
              return (same: listEquals(pixels, await _queueRgba(expected)), size: (expected.width, expected.height), hash: sha256.convert(pixels).toString());
            } finally { expected.dispose(); codec.dispose(); }
          }))!;
          expect((frame.width, frame.height), witness.size);
          expect(witness.same, isTrue);
          if (target != null) {
            debugPrintSynchronously('C37_COMPLETED_COPY $tag $phase row$i $target decoded=${frame.width}x${frame.height} opens=${opened(target)} reads=${reads(target)} bytes=${bytes(target)} rgba=${witness.hash}');
          } else {
            debugPrintSynchronously('C37_COMPLETED_LOCAL $tag $phase row$i decoded=${frame.width}x${frame.height} rgba=${witness.hash}');
          }
          return witness.hash;
        }
        Future<void> paint(String phase) async => debugPrintSynchronously('C37_COMPLETED_FRAME $tag $phase ${await _queuePaintHash(t, root)}');
        Future<void> mount(_StubDownloadsNotifier notifier) async {
          await t.pumpWidget(RepaintBoundary(key: root, child: _downloadsApp([], notifier: notifier, progressData: const {}, openDownloadsScreen: true, theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette), artworkDpr: full ? dpr : null)));
          await t.pumpAndSettle();
          final tab = find.text('المكتملة');
          expect(tab.hitTestable(), findsOneWidget);
          await t.tap(tab);
          await t.pumpAndSettle();
          await _awaitArtworkLookups(t);
        }
        Future<Completer<void>> open(int count) async {
          final hold = paths.hold = Completer<void>();
          final group = find.text('Black Torch');
          expect(group.hitTestable(), findsOneWidget);
          await t.tap(group);
          await t.pump();
          await t.pump();
          expect(find.byType(CompletedDownloadEpisodeCard), findsNWidgets(count));
          return hold;
        }
        Future<void> finishAnimation() async {
          await t.pump(const Duration(seconds: 2));
          await t.pump();
        }
        Future<void> checkHealthy(String phase, {bool changed = false}) async {
          await verify(0, encoded[shared]!, phase, target: shared);
          await verify(1, encoded[shared]!, phase, target: shared);
          expect(t.widget<RawImage>(raw(0)).image!.isCloneOf(t.widget<RawImage>(raw(1)).image!), isTrue);
          final target = changed ? replacement : cold;
          await verify(2, encoded[target]!, phase, target: target);
          await verify(3, savedBytes, phase, local: files.owned);
          await verify(4, encoded[localError]!, phase, target: localError);
          expect(leaf(3, ownedRemote), findsNothing);
          expect(counts(ownedRemote), (0, 0, 0));
          expect(find.descendant(of: card(4), matching: find.byWidgetPredicate((w) {
            if (w is! Image) return false;
            final provider = w.image is ResizeImage ? (w.image as ResizeImage).imageProvider : w.image;
            return provider is FileImage && provider.file.path == files.corrupt.path;
          })), findsOneWidget);
        }
        final notifier = _StubDownloadsNotifier(rows);
        try {
          expect(budget() == null, full);
          await mount(notifier);
          final hold = await open(rows.length);
          for (final (i, target) in [(0, shared), (1, shared), (2, cold), (3, ownedRemote), (4, localError), (5, bad), (6, bad)]) {
            expect(leaf(i, target), findsNothing);
            expect(counts(target), (0, 0, 0));
          }
          hold.complete();
          await _waitQueueArt(t, () => opened(bad) > 0 && leaf(5, bad).evaluate().length == 1 && leaf(6, bad).evaluate().length == 1, stage: '$tag held-corrupt-admission', diagnostics: diag);
          _assertCompletedStill(t, leaf(5, bad), bad, budget(), native());
          _assertCompletedStill(t, leaf(6, bad), bad, budget(), native());
          expect(raw(5), findsNothing);
          expect(raw(6), findsNothing);
          expect(reads(bad), 0);
          var errors = 0, unexpectedImages = 0;
          final stream = badStream = t.widget<OctoImage>(leaf(5, bad)).image.resolve(ImageConfiguration.empty);
          final listener = badListener = ImageStreamListener((info, _) { unexpectedImages++; info.dispose(); }, onError: (Object _, StackTrace? _) { errors++; });
          stream.addListener(listener);
          gate.complete();
          await _waitQueueArt(t, () => errors == 1 && find.descendant(of: leaf(6, bad), matching: find.byType(ThumbnailErrorPlaceholder)).evaluate().length == 1, stage: '$tag corrupt-explicit-and-banner', diagnostics: diag);
          stream.removeListener(listener);
          badListener = null;
          expect(unexpectedImages, 0);
          expect(raw(5), findsNothing);
          expect(raw(6), findsNothing);
          expect(find.descendant(of: leaf(5, bad), matching: find.byType(ThumbnailErrorPlaceholder)), findsNothing);
          expect(find.descendant(of: leaf(5, bad), matching: find.byType(ColoredBox)), findsWidgets);
          await checkHealthy('cold');
          await finishAnimation();
          for (final target in [shared, cold, localError, bad]) { expectCopies(target, 1); }
          debugPrintSynchronously('C37_COMPLETED_ERROR $tag $bad opens=${opened(bad)} reads=${reads(bad)} bytes=${bytes(bad)} errors=$errors');
          await paint('cold');

          // Update actual archive metadata in place; row identity and owned
          // files stay unchanged. The former corrupt rows use a warm source.
          final warm = {for (final target in [shared, cold, localError]) target: counts(target)};
          final updated = <DownloadItem>[rows[0], rows[1], row(2, replacement), rows[3], rows[4], row(5, shared), row(6, shared)];
          final oldFrame = t.widget<RawImage>(raw(2)).image!.clone();
          try {
            notifier.publish(updated);
            await _waitQueueArt(t, () => leaf(2, replacement).evaluate().length == 1 && raw(2).evaluate().length == 1 && !t.widget<RawImage>(raw(2)).image!.isCloneOf(oldFrame), stage: '$tag replacement', diagnostics: diag);
            expect(leaf(2, cold), findsNothing);
            await checkHealthy('replacement', changed: true);
            await verify(5, encoded[shared]!, 'replacement', target: shared);
            await verify(6, encoded[shared]!, 'replacement', target: shared);
          } finally { oldFrame.dispose(); }
          for (final entry in warm.entries) { expect(counts(entry.key), entry.value); }
          expectCopies(replacement, 1);
          await finishAnimation();
          await paint('replacement');

          // Reopen the same actual completed group. Successful cached keys
          // must remain warm, and a fast owned file must still win.
          final reopen = {for (final target in [shared, replacement, localError]) target: counts(target)};
          await t.tap(find.text('Black Torch'));
          await t.pumpAndSettle();
          expect(find.byType(CompletedDownloadEpisodeCard), findsNothing);
          final reopenHold = await open(updated.length);
          reopenHold.complete();
          await checkHealthy('reopen', changed: true);
          await verify(5, encoded[shared]!, 'reopen', target: shared);
          await verify(6, encoded[shared]!, 'reopen', target: shared);
          await finishAnimation();
          for (final entry in reopen.entries) { expect(counts(entry.key), entry.value); }
          await paint('reopen');

          if (!full) {
            highQualityArtwork.value = false;
            await t.pump();
            await checkHealthy('standard', changed: true);
            await verify(5, encoded[shared]!, 'standard', target: shared);
            await verify(6, encoded[shared]!, 'standard', target: shared);
            await finishAnimation();
            for (final target in [shared, replacement, localError]) { expectCopies(target, 2); }
            await paint('standard');
            final retained = {for (final target in [shared, replacement, localError]) target: counts(target)};
            highQualityArtwork.value = true;
            await t.pump();
            await checkHealthy('restored-quality', changed: true);
            await verify(5, encoded[shared]!, 'restored-quality', target: shared);
            await verify(6, encoded[shared]!, 'restored-quality', target: shared);
            await finishAnimation();
            for (final entry in retained.entries) { expect(counts(entry.key), entry.value); }
            await paint('restored-quality');
          }

          // Independent late-owned row: its owned lookup is deliberately
          // still pending at exactly 60ms, then recovers its original bytes.
          await t.pumpWidget(const SizedBox.shrink());
          await t.pump();
          await mount(_StubDownloadsNotifier([lateRow]));
          final lateHold = await open(1);
          await t.pump(const Duration(milliseconds: 59));
          expect(leaf(7, lateRemote), findsNothing);
          expect(counts(lateRemote), (0, 0, 0));
          await t.pump(const Duration(milliseconds: 1));
          expect(leaf(7, lateRemote), findsOneWidget);
          expect(lateHold.isCompleted, isFalse);
          await verify(7, encoded[lateRemote]!, 'grace-60ms', target: lateRemote);
          expectCopies(lateRemote, 1);
          await finishAnimation();
          expect(lateHold.isCompleted, isFalse);
          await paint('late-remote');
          final lateCounts = counts(lateRemote);
          lateHold.complete();
          await _waitQueueArt(t, () => leaf(7, lateRemote).evaluate().isEmpty && raw(7).evaluate().length == 1, stage: '$tag owned-late-arrival', diagnostics: diag);
          await verify(7, lateBytes, 'late-owned', local: files.lateFile);
          await finishAnimation();
          expect(counts(lateRemote), lateCounts);
          expect(await t.runAsync(files.owned.readAsBytes), savedBytes);
          expect(await t.runAsync(files.lateFile.readAsBytes), lateBytes);
          expect(await t.runAsync(files.corrupt.length), 8);
          await paint('late-owned');
          expect(t.takeException(), isNull);
        } finally {
          if (!gate.isCompleted) gate.complete();
          final hold = paths.hold;
          if (hold != null && !hold.isCompleted) hold.complete();
          if (badListener != null) badStream?.removeListener(badListener!);
          await t.pumpWidget(const SizedBox.shrink());
          await t.pump();
          manager.store.fileSystem = oldFiles;
          highQualityArtwork.value = oldQuality;
          imageCache..clear()..clearLiveImages();
          t.view.reset();
        }
      }, variant: TargetPlatformVariant.only(platform));
    }
  });
}
