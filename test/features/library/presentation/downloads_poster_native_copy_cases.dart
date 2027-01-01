part of 'downloads_tab_test.dart';

const _stockDownloadPosterCopy = bool.fromEnvironment('STOCK_DOWNLOAD_POSTER_COPY');
const _downloadPhotoW = 640;
const _downloadPhotoH = 960;

final class _MeasuredQueueArtFile extends artwork_fs.ForwardingFileSystemEntity<artwork_fs.File, File>
    with artwork_fs.ForwardingFile {
  _MeasuredQueueArtFile(this.delegate, this.onRead);
  @override final artwork_fs.File delegate;
  final void Function(int) onRead;
  @override artwork_fs.FileSystem get fileSystem => delegate.fileSystem;
  @override artwork_fs.File wrapFile(File delegate) => _MeasuredQueueArtFile(fileSystem.file(delegate.path), onRead);
  @override artwork_fs.Directory wrapDirectory(Directory delegate) => fileSystem.directory(delegate.path);
  @override artwork_fs.Link wrapLink(Link delegate) => fileSystem.link(delegate.path);
  @override Future<Uint8List> readAsBytes() async {
    final data = await delegate.readAsBytes();
    onRead(data.length);
    return data;
  }
}

final class _QueueArtReads implements FileSystem {
  _QueueArtReads(this.delegate, this.heldName, this.release);
  final FileSystem delegate;
  final String heldName;
  final Future<void> release;
  final opened = <String>[];
  final reads = <String, int>{};
  final bytes = <String, int>{};
  @override Future<artwork_fs.File> createFile(String name) async {
    opened.add(name);
    if (name == heldName) await release;
    final file = await delegate.createFile(name);
    return _MeasuredQueueArtFile(file, (length) {
      reads.update(name, (count) => count + 1, ifAbsent: () => 1);
      bytes.update(name, (count) => count + length, ifAbsent: () => length);
    });
  }
}

Uint8List _queuePhoto(int seed) {
  final source = Uint8List(_downloadPhotoW * _downloadPhotoH * 4);
  var value = seed;
  for (var i = 0; i < source.length; i += 4) {
    value = (value * 1664525 + 1013904223) & 0xffffffff;
    source[i] = value >> 24;
    source[i + 1] = value >> 16;
    source[i + 2] = value >> 8;
    source[i + 3] = 255;
  }
  return artwork_image.encodeJpg(artwork_image.Image.fromBytes(width: _downloadPhotoW, height: _downloadPhotoH, bytes: source.buffer, order: artwork_image.ChannelOrder.rgba), quality: 93);
}

Finder _queuePosterLeaf(String url) => find.byWidgetPredicate((w) => _downloadPosterLeafUrl(w) == url, description: 'Downloaded poster $url');
Finder _queueRawImage(Finder owner) => find.descendant(of: owner, matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null));
Future<Uint8List> _queueRgba(ui.Image image) async => Uint8List.sublistView((await image.toByteData(format: ui.ImageByteFormat.rawRgba))!);

Future<void> _waitQueueArt(
  WidgetTester t,
  bool Function() predicate, {
  required String stage,
  String Function()? diagnostics,
}) async {
  var polls = 0;
  for (; polls < 250 && !predicate(); polls++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8)));
    await t.pump();
  }
  final ready = predicate();
  debugPrintSynchronously('DOWNLOAD_POSTER_READY $stage ready=$ready polls=$polls${ready || diagnostics == null ? '' : ' ${diagnostics()}'}');
  expect(ready, isTrue, reason: '$stage did not settle; ${ready ? '' : diagnostics?.call() ?? ''}');
}

Future<File?> _waitQueueOwnedLookup(WidgetTester t, Future<File?> future, String stage) async {
  var done = false;
  File? result;
  Object? failure;
  StackTrace? stack;
  unawaited(future.then<void>((file) {
    result = file;
    done = true;
  }, onError: (Object error, StackTrace trace) {
    failure = error;
    stack = trace;
    done = true;
  }));
  await _waitQueueArt(t, () => done, stage: stage);
  if (failure != null) Error.throwWithStackTrace(failure!, stack!);
  return result;
}

void _assertQueueLeaf(WidgetTester t, String url, int? width, bool native) {
  final leaf = t.widget<OctoImage>(_queuePosterLeaf(url));
  final image = leaf.image;
  final provider = (image is ResizeImage ? image.imageProvider : image) as CachedNetworkImageProvider;
  final stock = CachedNetworkImageProvider(url);
  expect(provider, stock);
  expect(stock, provider);
  expect(provider.hashCode, stock.hashCode);
  expect(provider.cacheManager, isNull);
  expect(provider.cacheKey, isNull);
  expect(provider.headers, isNull);
  expect(provider is QueuedPosterImageProvider, native);
  if (provider is QueuedPosterImageProvider) expect(provider.reportProgress, isTrue);
  expect(image is ResizeImage ? image.width : null, width);
  expect(leaf.fit, BoxFit.cover);
  expect(leaf.alignment, Alignment.center);
  expect(leaf.width, 80);
  expect(leaf.height, 120);
  expect(leaf.filterQuality, FilterQuality.medium);
  expect(leaf.fadeInDuration, const Duration(milliseconds: 500));
  expect(leaf.fadeOutDuration, const Duration(milliseconds: 1000));
  expect(leaf.fadeInCurve, Curves.easeIn);
  expect(leaf.fadeOutCurve, Curves.easeOut);
  expect(leaf.gaplessPlayback, isFalse);
  expect(leaf.placeholderBuilder, isNotNull);
  expect(leaf.progressIndicatorBuilder, isNull);
}

Future<String> _verifyQueueFrame(WidgetTester t, Finder owner, Uint8List encoded, int? budget, {String? networkUrl, bool native = false}) async {
  final raw = _queueRawImage(owner);
  final width = math.min(budget ?? _downloadPhotoW, _downloadPhotoW);
  await _waitQueueArt(t, () => raw.evaluate().any((e) => (e.widget as RawImage).image?.width == width), stage: 'decoded ${networkUrl ?? 'owned file'} width=$width');
  expect(raw, findsOneWidget);
  expect(t.getSize(raw), const Size(80, 120));
  if (networkUrl != null) {
    _assertQueueLeaf(t, networkUrl, budget, native);
    final leaf = t.widget<OctoImage>(owner);
    final actual = await leaf.image.obtainKey(ImageConfiguration.empty);
    final key = await ResizeImage.resizeIfNeeded(budget, null, CachedNetworkImageProvider(networkUrl)).obtainKey(ImageConfiguration.empty);
    expect(actual, key);
    expect(actual.hashCode, key.hashCode);
    expect(PaintingBinding.instance.imageCache.statusForKey(key).keepAlive, isTrue);
  }
  final frame = t.widget<RawImage>(raw).image!;
  final result = (await t.runAsync(() async {
    final codec = await ui.instantiateImageCodec(encoded, targetWidth: budget, allowUpscaling: false);
    final expected = (await codec.getNextFrame()).image;
    try {
      final pixels = await _queueRgba(frame), stock = await _queueRgba(expected);
      return (same: listEquals(pixels, stock), width: expected.width, height: expected.height, hash: sha256.convert(pixels).toString());
    } finally { expected.dispose(); codec.dispose(); }
  }))!;
  expect((frame.width, frame.height), (result.width, result.height));
  expect(result.same, isTrue, reason: 'The actual mounted poster keeps the original decode pixels');
  return result.hash;
}

Future<String> _queuePaintHash(WidgetTester t, Key key) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(key));
  return (await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try { return sha256.convert(await _queueRgba(image)).toString(); }
    finally { image.dispose(); }
  }))!;
}

void downloadsPosterNativeCopyCases() {
  group('Bounded Downloads remote poster buffer', () {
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
      testWidgets('Actual queue and archive poster cache copies ($platform full=$full)', (t) async {
        final tag = '${platform.name}-${full ? 'full' : 'bounded'}';
        final root = ValueKey('download-poster-copy-$tag');
        String url(String id) => 'https://download-copy.fixture.invalid/$tag/$id.jpg';
        final shared = url('shared'), other = url('other'), bad = url('bad');
        final cold = url('cold'), ownedRemote = url('owned-remote'), localError = url('local-error');
        final localId = '$tag-owned-art', corruptId = '$tag-corrupt-owned-art';
        final ownedBytes = _queuePhoto(81);
        final encoded = <String, Uint8List>{shared: _queuePhoto(71), other: _queuePhoto(72), cold: _queuePhoto(73), localError: _queuePhoto(74), ownedRemote: _queuePhoto(75), bad: Uint8List.fromList([1, 2, 3, 4])};
        final names = <String, String>{};
        final manager = DefaultCacheManager();
        expect(CachedNetworkImageProvider.defaultCacheManager, same(manager));
        await _prepareArtworkStorage(t);
        Future<File> saveOwned(String id, Uint8List bytes) async {
          final folder = Directory(p.join(_artworkFixtureRoot.path, 'download_artwork_v2', sha256.convert(utf8.encode(id)).toString()));
          await folder.create(recursive: true);
          final file = File(p.join(folder.path, 'poster.img'));
          await file.writeAsBytes(bytes, flush: true);
          return file;
        }
        final files = (await t.runAsync(() async {
          for (final entry in encoded.entries) {
            await manager.putFile(entry.key, entry.value, fileExtension: 'jpg', maxAge: const Duration(hours: 1));
            names[entry.key] = (await manager.getFileFromCache(entry.key))!.file.path.split(Platform.pathSeparator).last;
          }
          final local = await saveOwned(localId, ownedBytes);
          final corrupt = await saveOwned(corruptId, (await _episodeArtworkPng(const Color(0xffbf4f24))).sublist(0, 35));
          expect((await existingDownloadedPosterArtwork(localId))?.path, local.path);
          expect((await existingDownloadedPosterArtwork(corruptId))?.path, corrupt.path);
          return (local: local, corrupt: corrupt);
        }))!;
        final oldFiles = manager.store.fileSystem;
        final gate = Completer<void>();
        final work = _QueueArtReads(oldFiles, names[shared]!, gate.future);
        manager.store.fileSystem = work;
        final quality = highQualityArtwork.value;
        highQualityArtwork.value = true;
        t.view.physicalSize = const Size(860, 2560);
        t.view.devicePixelRatio = 2;
        final cache = PaintingBinding.instance.imageCache;
        cache..clear()..clearLiveImages();
        final dpr = full ? 24.0 : 2.0;
        int? budget() => artworkDisplayDecodeWidth(paintedWidth: 80, devicePixelRatio: dpr, highQuality: highQualityArtwork.value, sizeHighQualityToDisplay: true);
        bool native() => !_stockDownloadPosterCopy && platform != TargetPlatform.windows && budget() != null;
        MultimediaItem media(String id, String title, String poster) => _blackTorch().copyWith(url: 'https://download-copy-title.invalid/$tag/$id', title: title, posterUrl: poster);
        final sharedMedia = media('shared', 'مدينة مشتركة', shared);
        final otherMedia = media('other', 'رحلة قادمة', other);
        final badMedia = media('bad', 'ملف بلا صورة', bad);
        DownloadItem active(double progress) => DownloadItem(
          task: _task(taskId: '$tag-active-shared', filename: 'queue.mp4'), status: TaskStatus.running,
          progress: progress, item: sharedMedia, episode: _episode9(), timestamp: 30, logicalId: '$tag-live',
        );
        String tracking(String id) => 'https://download-copy-title.invalid/$tag/$id/episode-9';
        final activeOther = _item(
          taskId: '$tag-active-other', timestamp: 29, status: TaskStatus.paused,
          media: otherMedia, logicalId: '$tag-live-other',
          metaData: tracking('other'), episode: _episode9().copyWith(url: tracking('other')),
        );
        final activeBad = _item(
          taskId: '$tag-active-bad', timestamp: 28, status: TaskStatus.paused,
          media: badMedia, logicalId: '$tag-live-bad',
          metaData: tracking('bad'), episode: _episode9().copyWith(url: tracking('bad')),
        );
        final archive = <DownloadItem>[
          _item(taskId: '$tag-archive-shared', timestamp: 10, media: sharedMedia, logicalId: '$tag-complete-shared'),
          _item(taskId: '$tag-archive-cold', timestamp: 9, media: media('cold', 'أرشيف بعيد', cold), logicalId: '$tag-cold'),
          _item(taskId: '$tag-archive-owned', timestamp: 8, media: media('owned', 'أرشيف محفوظ', ownedRemote), logicalId: localId),
          _item(taskId: '$tag-archive-corrupt', timestamp: 7, media: media('corrupt', 'أرشيف بديل', localError), logicalId: corruptId),
        ];
        final rows = [active(.4), activeOther, activeBad, ...archive];
        final notifier = _StubDownloadsNotifier(rows);
        String diag() {
          final rowCounts = [for (final row in rows) '${row.id}:${find.byKey(ValueKey(row.id)).evaluate().length}'];
          final leafCounts = [for (final target in encoded.keys) '${Uri.parse(target).pathSegments.last}:leaf=${_queuePosterLeaf(target).evaluate().length},raw=${_queueRawImage(_queuePosterLeaf(target)).evaluate().length},opened=${work.opened.contains(names[target])},reads=${work.reads[names[target]] ?? 0}'];
          return 'rows=$rowCounts artwork=$leafCounts';
        }
        void expectCopies(String target, int copies) {
          final name = names[target]!;
          expect(work.opened.where((value) => value == name), isNotEmpty);
          expect(work.reads[name] ?? 0, copies, reason: '$tag $target encoded reads');
          expect(work.bytes[name] ?? 0, copies * encoded[target]!.length);
        }
        Future<String> verify(String phase, String target) async {
          final hash = await _verifyQueueFrame(t, _queuePosterLeaf(target), encoded[target]!, budget(), networkUrl: target, native: native());
          final image = t.widget<RawImage>(_queueRawImage(_queuePosterLeaf(target))).image!;
          final name = names[target]!;
          debugPrintSynchronously('DOWNLOAD_POSTER_COPY $tag $phase $target decoded=${image.width}x${image.height} reads=${work.reads[name] ?? 0} bytes=${work.bytes[name] ?? 0} rgba=$hash');
          return hash;
        }
        Future<void> paint(String phase) async => debugPrintSynchronously('DOWNLOAD_POSTER_FRAME $tag $phase ${await _queuePaintHash(t, root)}');
        try {
          expect(collapseDuplicateDownloads(rows).visible.map((row) => row.id).toList(), rows.map((row) => row.id).toList(), reason: 'Fixture tasks must remain distinct after the real queue identity projection');
          await t.pumpWidget(RepaintBoundary(key: root, child: _downloadsApp([], notifier: notifier, progressData: const {}, openDownloadsScreen: true, theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette), artworkDpr: full ? dpr : null)));
          await _waitQueueArt(t, () => work.opened.contains(names[shared]!) && _queuePosterLeaf(shared).evaluate().length == 1, stage: '$tag held-admission', diagnostics: diag);
          expect(budget() == null, full);
          _assertQueueLeaf(t, shared, budget(), native());
          expect(_queueRawImage(_queuePosterLeaf(shared)), findsNothing);
          expect(work.reads[names[shared]] ?? 0, 0);
          gate.complete();
          await _waitQueueArt(t, () => _queueRawImage(_queuePosterLeaf(shared)).evaluate().length == 1 && _queueRawImage(_queuePosterLeaf(other)).evaluate().length == 1, stage: '$tag active-valid-decodes', diagnostics: diag);
          final badRow = find.byKey(ValueKey(activeBad.id));
          expect(badRow, findsOneWidget);
          final badLeaf = find.descendant(of: badRow, matching: _queuePosterLeaf(bad));
          expect(badLeaf, findsOneWidget);
          await _waitQueueArt(t, () => find.descendant(of: badLeaf, matching: find.byIcon(Icons.movie_outlined)).evaluate().isNotEmpty, stage: '$tag corrupt-network-fallback', diagnostics: diag);
          expect(_queueRawImage(badLeaf), findsNothing);
          await t.pump(const Duration(seconds: 2));
          await t.pump();
          final sharedHash = await verify('active', shared);
          final otherHash = await verify('active', other);
          expectCopies(shared, native() ? 0 : 1);
          expectCopies(other, native() ? 0 : 1);
          expectCopies(bad, native() ? 0 : 1);
          await paint('active');

          final originalLeaf = t.widget<OctoImage>(_queuePosterLeaf(shared));
          notifier.publish([active(.78), activeOther, activeBad, ...archive]);
          await t.pump(const Duration(seconds: 1));
          await t.pump();
          expect(t.widget<OctoImage>(_queuePosterLeaf(shared)), same(originalLeaf));
          expect(await verify('transfer', shared), sharedHash);
          expectCopies(shared, native() ? 0 : 1);
          await paint('transfer');

          final tabs = find.byType(FilterStyleTabBar);
          final l10n = AppLocalizations.of(t.element(tabs))!;
          final completed = find.descendant(of: tabs, matching: find.text(l10n.downloadsTabCompleted));
          final queue = find.descendant(of: tabs, matching: find.text(l10n.downloads));
          expect(completed.hitTestable(), findsOneWidget);
          final retainedName = names[ownedRemote]!;
          expect(work.opened, isNot(contains(retainedName)), reason: 'Archive must not have started its retained remote poster on the queue');
          await t.tap(completed);
          // Do not advance 100ms animation frames past the production 60ms
          // local-art grace while its real disk worker is still pending.
          // Wait each newly mounted actual group lookup before advancing
          // the next transition frame; missing groups still use their URLs.
          final settled = Map<Future<File?>, File?>.identity();
          final lookupBuilders = find.descendant(
            of: find.byWidgetPredicate(
              (w) => w is ArtworkDecode && w.paintedWidth == 80,
              skipOffstage: false,
            ),
            matching: find.byWidgetPredicate(
              (w) => w is FutureBuilder<File?>,
              skipOffstage: false,
            ),
            skipOffstage: false,
          );
          for (var step = 0; step < 60 && settled.length < archive.length; step++) {
            await t.pump(step == 0 ? Duration.zero : const Duration(milliseconds: 8));
            final builders = t.widgetList<FutureBuilder<File?>>(lookupBuilders).toList();
            for (final builder in builders) {
              final future = builder.future;
              if (future == null || settled.containsKey(future)) continue;
              settled[future] = await _waitQueueOwnedLookup(t, future, '$tag archive-owned-${settled.length}');
            }
          }
          expect(settled, hasLength(archive.length));
          expect(settled.values.whereType<File>().map((file) => file.path), unorderedEquals([files.local.path, files.corrupt.path]));
          expect(settled.values.where((file) => file == null), hasLength(2));
          expect(work.opened, isNot(contains(retainedName)), reason: 'Actual retained lookup completed before its grace');
          await t.pumpAndSettle();
          await _waitQueueArt(t, () => _queueRawImage(_queuePosterLeaf(shared)).evaluate().length == 1 && _queueRawImage(_queuePosterLeaf(cold)).evaluate().length == 1 && _queueRawImage(_queuePosterLeaf(localError)).evaluate().length == 1, stage: '$tag archive-decodes', diagnostics: diag);
          await t.pump(const Duration(seconds: 2));
          await t.pump();
          expect(await verify('archive-warm', shared), sharedHash);
          await verify('archive-cold', cold);
          await verify('archive-corrupt-owned-fallback', localError);
          expectCopies(shared, native() ? 0 : 1);
          expectCopies(cold, native() ? 0 : 1);
          expectCopies(localError, native() ? 0 : 1);
          expect(work.opened, isNot(contains(names[ownedRemote])));
          expect(_queuePosterLeaf(ownedRemote), findsNothing);
          final local = find.byWidgetPredicate((w) {
            if (w is! Image || w.width != 80 || w.height != 120) return false;
            final image = w.image;
            final provider = image is ResizeImage ? image.imageProvider : image;
            return provider is FileImage && provider.file.path == files.local.path;
          });
          expect(local, findsOneWidget);
          final localHash = await _verifyQueueFrame(t, local, ownedBytes, budget());
          debugPrintSynchronously('DOWNLOAD_POSTER_LOCAL $tag rgba=$localHash');
          expect(await t.runAsync(files.corrupt.length), 35);
          final corruptedLocal = find.byWidgetPredicate((w) {
            if (w is! Image || w.width != 80 || w.height != 120) return false;
            final image = w.image;
            final provider = image is ResizeImage ? image.imageProvider : image;
            return provider is FileImage && provider.file.path == files.corrupt.path;
          });
          expect(corruptedLocal, findsOneWidget);
          expect(find.descendant(of: corruptedLocal, matching: _queuePosterLeaf(localError)), findsOneWidget);
          await paint('archive');

          expect(queue.hitTestable(), findsOneWidget);
          await t.tap(queue);
          await t.pumpAndSettle();
          expect(await verify('queue-return', shared), sharedHash);
          expect(await verify('queue-return', other), otherHash);
          expectCopies(shared, native() ? 0 : 1);
          expectCopies(other, native() ? 0 : 1);
          await paint('queue-return');
          if (!full) {
            highQualityArtwork.value = false;
            await t.pump();
            await _waitQueueArt(t, () => _queueRawImage(_queuePosterLeaf(shared)).evaluate().any((e) => (e.widget as RawImage).image?.width == budget()), stage: '$tag quality-decode', diagnostics: diag);
            await t.pump(const Duration(seconds: 2));
            await t.pump();
            await verify('standard', shared);
            await verify('standard', other);
            expectCopies(shared, native() ? 0 : 2);
            expectCopies(other, native() ? 0 : 2);
            await paint('standard');
          }
        } finally {
          if (!gate.isCompleted) gate.complete();
          await t.pumpWidget(const SizedBox.shrink());
          await t.pump();
          manager.store.fileSystem = oldFiles;
          highQualityArtwork.value = quality;
          cache..clear()..clearLiveImages();
          t.view.reset();
        }
      }, variant: TargetPlatformVariant.only(platform));
    }
  });
}
