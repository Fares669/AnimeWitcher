part of 'custom_lists_screen_test.dart';

void customListCoverNativeCopyCases() {
  late Directory root;
  late PathProviderPlatform oldPaths;
  late BaseCacheManager originalManager;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('aw-c39-cover-route-');
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = CoverFixturePaths(root.path);
    originalManager = CachedNetworkImageProvider.defaultCacheManager;
    // Keep both real cache roots available for all existing route tests.
    await originalManager.getFileFromCache('c39-route-init');
    await posterCacheManager.getFileFromCache('c39-route-init');
  });
  tearDownAll(() async {
    CachedNetworkImageProvider.defaultCacheManager = originalManager;
    try {
      await posterCacheManager.dispose();
      await originalManager.dispose();
    } finally {
      PathProviderPlatform.instance = oldPaths;
      await root.delete(recursive: true);
    }
  });
  group('C39 actual list cover-picker native copy', () {
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.windows]) {
      testWidgets('C39 real cover picker uses shared exact 44 and 48dp source ($platform)', (t) async {
        final tag = platform.name;
        final origin = 'https://c39-cover-route.fixture.invalid/$tag';
        final a = '$origin/a.png', b = '$origin/b.png', bad = '$origin/bad.png';
        final first = transparentCoverPng(91), second = transparentCoverPng(92), third = transparentCoverPng(93);
        final corruptBytes = Uint8List.fromList([1, 2, 3, 4]);
        final encoded = <String, Uint8List>{a: first, b: second, bad: corruptBytes};
        var network = 0;
        final local = (await t.runAsync(() async {
          final name = 'aw_c39_route_$tag';
          final manager = MeasuredCoverCache(Config(name, repo: JsonCacheInfoRepository(databaseName: name), fileService: HttpFileService(httpClient: MockClient((request) async {
            network++;
            return http.Response('expected only seed files', 404);
          }))));
          for (final entry in encoded.entries) {
            await manager.putFile(entry.key, entry.value, fileExtension: 'png', maxAge: const Duration(hours: 1));
          }
          // The larger details-grid artwork already has its separate public
          // poster namespace. Seed its real files too, including a healthy
          // file for the independently damaged default-cache cover.
          for (final (url, bytes) in [(a, first), (b, second), (bad, third)]) {
            await posterCacheManager.putFile(url, bytes, fileExtension: 'png', maxAge: const Duration(hours: 1));
          }
          return manager;
        }))!;
        CachedNetworkImageProvider.defaultCacheManager = local;
        local.clearCounters();
        final imageCache = PaintingBinding.instance.imageCache;
        imageCache..clear()..clearLiveImages();
        final itemA = _fakeTitle('رحلة الغابة', 'watch/c39-$tag-a').copyWith(posterUrl: a);
        final itemB = _fakeTitle('أغنية المحيط', 'watch/c39-$tag-b').copyWith(posterUrl: b);
        final itemBad = _fakeTitle('مدينة بعيدة', 'watch/c39-$tag-bad').copyWith(posterUrl: bad);
        final coverA = CustomListCover.poster(animeId: customListAnimeId(itemA)!, posterUrl: a);
        final coverB = CustomListCover.poster(animeId: customListAnimeId(itemB)!, posterUrl: b);
        final coverBad = CustomListCover.poster(animeId: customListAnimeId(itemBad)!, posterUrl: bad);
        final remote = _CoverRemote(CustomLibraryList(id: 'c39-list-$tag', name: _listName, description: _description, items: [itemA, itemB, itemBad], cover: coverA));
        final owner = CustomLibraryScope.native(uid: 'c39-owner-$tag', remote: remote);
        const budget = 96;
        final native = nativeCustomCoverCopy(budget);
        final row = _action('custom-list-${remote.list.id}');
        Finder choice(MultimediaItem item) => _action('custom-list-cover-poster-${customListAnimeId(item)}');
        Finder cover(Finder owner) => find.descendant(of: owner, matching: find.byType(CustomListCoverView));
        Finder leaf(Finder owner, String url) => find.descendant(of: cover(owner), matching: find.byWidgetPredicate((w) => coverFixtureSource(w)?.url == url));
        Finder raw(Finder owner, String url) => find.descendant(of: leaf(owner, url), matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null));
        String diag() => 'row=${row.evaluate().length} choices=${[for (final item in [itemA, itemB, itemBad]) '${customListAnimeId(item)}:${choice(item).evaluate().length}']} counters=${[for (final url in encoded.keys) '${Uri.parse(url).pathSegments.last}:${local.counts(url)}']}';
        Future<void> waitFor(bool Function() ready, String stage) async {
          for (var i = 0; i < 260 && !ready(); i++) {
            await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8)));
            await t.pump(const Duration(milliseconds: 20));
          }
          expect(ready(), isTrue, reason: '$tag $stage ${diag()}');
        }
        Future<void> settle() async { await t.pump(const Duration(seconds: 2)); await t.pump(); }
        Future<String> verify(Finder owner, String url, Size geometry, String phase) async {
          await waitFor(() => raw(owner, url).evaluate().length == 1 && t.widget<RawImage>(raw(owner, url)).image?.width == budget, '$phase $url frame');
          expect(cover(owner), findsOneWidget);
          expect(t.getSize(cover(owner)), geometry);
          expect(t.getSize(raw(owner, url)), geometry);
          final mounted = t.widget<OctoImage>(leaf(owner, url));
          expectCoverProvider(mounted, url, budget);
          final actual = await mounted.image.obtainKey(ImageConfiguration.empty);
          final expected = await ResizeImage.resizeIfNeeded(budget, null, CachedNetworkImageProvider(url)).obtainKey(ImageConfiguration.empty);
          expect(actual, expected); expect(actual.hashCode, expected.hashCode);
          expect(imageCache.statusForKey(expected).keepAlive, isTrue);
          final frame = t.widget<RawImage>(raw(owner, url)).image!;
          final hash = await verifyCoverRgba(t, frame, encoded[url]!, budget);
          final (requests, results, reads, bytes) = local.counts(url);
          debugPrintSynchronously('C39_COVER_ROUTE $tag $phase $url size=${geometry.width}x${geometry.height} budget=$budget decoded=${frame.width}x${frame.height} requests=$requests results=$results reads=$reads bytes=$bytes rgba=$hash');
          return hash;
        }
        Future<void> paint(String phase) async {
          // A real file decode can finish on the frame after an animation
          // was sampled. Require the complete, unmasked tree to have no
          // scheduled animation/layout frame and the exact same pixels on
          // three successive real-time polls. Do not record a transient
          // dialog or image fade as a settled frame.
          String? previous;
          var stable = 0;
          for (var i = 0; i < 80; i++) {
            await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8)));
            await t.pump(const Duration(milliseconds: 16));
            if (t.binding.hasScheduledFrame || t.binding.transientCallbackCount != 0) {
              previous = null;
              stable = 0;
              continue;
            }
            final hash = await coverFrameHash(t, _capture);
            stable = hash == previous ? stable + 1 : 1;
            previous = hash;
            if (stable == 3) {
              debugPrintSynchronously('C39_COVER_FRAME $tag $phase $hash');
              return;
            }
          }
          fail('$tag $phase did not paint three stable idle full frames; ${diag()}');
        }
        Finder gridLeaf(MultimediaItem item) => find.descendant(
          of: _posterCard(item.title),
          matching: find.byWidgetPredicate((w) => coverFixtureSource(w)?.url == item.posterUrl),
        );
        Finder gridRaw(MultimediaItem item) => find.descendant(
          of: gridLeaf(item),
          matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null),
        );
        Future<void> verifyGridBackdrop() async {
          // The picker is translucent: the actual details grid still paints
          // behind its barrier. A mounted card is not proof its separate
          // poster-cache image has decoded. Wait for and verify the real
          // larger grid artwork before pushing the dialog, then settle its
          // existing fade. The corrupt default-cache cover has a deliberately
          // valid, separately seeded grid image.
          final photos = [(itemA, first), (itemB, second), (itemBad, third)];
          await waitFor(() => photos.every((entry) => gridRaw(entry.$1).evaluate().length == 1), 'all three actual grid backdrop frames');
          for (final (item, source) in photos) {
            expect(gridLeaf(item), findsOneWidget);
            final mounted = t.widget<OctoImage>(gridLeaf(item));
            final provider = coverFixtureSource(mounted)!;
            expect(provider.cacheManager, same(posterCacheManager));
            final width = mounted.image is ResizeImage ? (mounted.image as ResizeImage).width : null;
            final key = await mounted.image.obtainKey(ImageConfiguration.empty);
            final expected = await ResizeImage.resizeIfNeeded(width, null, CachedNetworkImageProvider(item.posterUrl, cacheManager: posterCacheManager)).obtainKey(ImageConfiguration.empty);
            expect(key, expected);
            expect(imageCache.statusForKey(key).pending, isFalse);
            expect(imageCache.statusForKey(key).keepAlive, isTrue);
            final image = t.widget<RawImage>(gridRaw(item)).image!;
            final hash = await verifyCoverRgba(t, image, source, width ?? 640);
            debugPrintSynchronously('C39_COVER_GRID $tag ${item.posterUrl} budget=$width decoded=${image.width}x${image.height} rgba=$hash');
          }
          await settle();
          await t.pumpAndSettle();
          expect(ModalRoute.of(t.element(_posterCard(itemA.title)))?.animation?.status, AnimationStatus.completed);
        }
        void cold(String url) => expect(local.counts(url), (1, 1, native ? 0 : 1, native ? 0 : encoded[url]!.length));
        const rowSize = Size.square(48), choiceSize = Size.square(44);
        ui.Image? initialImage, pickedImage;
        try {
          final fx = await _open(t, size: const Size(430, 1000), dpr: 2, themeOverride: AppTheme.createPaletteTheme(AppTheme.oceanPalette));
          fx.container.read(_ownerProvider.notifier).useScope(owner);
          await _tap(t, _action('open-custom-lists'));
          expect(row.hitTestable(), findsOneWidget);
          final originalHash = await verify(row, a, rowSize, 'overview-cold');
          await settle();
          cold(a);
          expect(local.counts(b), (0, 0, 0, 0)); expect(local.counts(bad), (0, 0, 0, 0));
          final originalBacking = t.widget<RawImage>(raw(row, a)).image!.clone();
          initialImage = originalBacking;
          await paint('overview');

          await _tap(t, row);
          expect(_posterCard(itemA.title), findsOneWidget);
          expect(_posterCard(itemB.title), findsOneWidget);
          expect(_posterCard(itemBad.title), findsOneWidget);
          await verifyGridBackdrop();
          await _tap(t, _action('custom-list-actions'));
          await _tap(t, _action('custom-list-choose-cover'));
          // Selected poster cover starts with its public title choices shown.
          final aChoice = choice(itemA), bChoice = choice(itemB), badChoice = choice(itemBad);
          for (final target in [aChoice, bChoice, badChoice]) expect(target.hitTestable(), findsOneWidget);
          expect(t.widget<ListTile>(aChoice).selected, isTrue);
          expect(t.widget<ListTile>(bChoice).selected, isFalse);
          expect(await verify(aChoice, a, choiceSize, 'picker-warm'), originalHash);
          expect(t.widget<RawImage>(raw(aChoice, a)).image!.isCloneOf(originalBacking), isTrue);
          final newHash = await verify(bChoice, b, choiceSize, 'picker-cold');
          final selectedBacking = t.widget<RawImage>(raw(bChoice, b)).image!.clone();
          pickedImage = selectedBacking;
          final badLeaf = leaf(badChoice, bad);
          expect(badLeaf, findsOneWidget);
          expectCoverProvider(t.widget<OctoImage>(badLeaf), bad, budget);
          final badKey = await t.widget<OctoImage>(badLeaf).image.obtainKey(ImageConfiguration.empty);
          await waitFor(() => (local.results[bad] ?? 0) == 1 && !imageCache.statusForKey(badKey).pending, 'corrupt actual cache decode');
          await settle();
          expect(raw(badChoice, bad), findsNothing);
          expect(find.descendant(of: cover(badChoice), matching: find.text(coverBad.preset.symbol)), findsOneWidget);
          expect(t.getSize(cover(badChoice)), choiceSize);
          for (final url in [a,b,bad]) cold(url);
          expect(ModalRoute.of(t.element(find.byType(AlertDialog)))?.animation?.status, AnimationStatus.completed);
          for (final item in [itemA, itemB, itemBad]) expect(gridRaw(item), findsOneWidget);
          final (requests, results, reads, bytes) = local.counts(bad);
          debugPrintSynchronously('C39_COVER_ERROR $tag $bad requests=$requests results=$results reads=$reads bytes=$bytes fallback=true');
          await paint('picker');

          await _tap(t, bChoice);
          expect(t.widget<ListTile>(bChoice).selected, isTrue);
          expect(t.widget<ListTile>(aChoice).selected, isFalse);
          expect(find.descendant(of: bChoice, matching: find.byIcon(Icons.check_rounded)), findsOneWidget);
          expect(remote.coverWrites, isEmpty);
          final save = _action('custom-list-save-cover');
          expect(save.hitTestable(), findsOneWidget);
          remote.rejectCover = true;
          await _tap(t, save);
          expect(find.text('تعذّرت مزامنة التغيير مع السيرفر.'), findsOneWidget);
          expect(remote.coverWrites, [(remote.list.id, coverB)]);
          expect(remote.list.cover, coverA);
          expect(fx.container.read(customListsProvider).requireValue.single.cover, coverA);
          expect(fx.container.read(_ownerProvider), same(owner));
          expect(save.hitTestable(), findsOneWidget);
          await paint('rejected');
          remote.rejectCover = false;
          await _tap(t, save);
          expect(remote.coverWrites, [(remote.list.id, coverB), (remote.list.id, coverB)]);
          expect(remote.list.cover, coverB);
          expect(fx.container.read(customListsProvider).requireValue.single.cover, coverB);
          expect(find.byType(AlertDialog), findsNothing);
          await _back(t);
          expect(row.hitTestable(), findsOneWidget);
          expect(await verify(row, b, rowSize, 'saved-overview'), newHash);
          await settle();
          expect(t.widget<RawImage>(raw(row, b)).image!.isCloneOf(selectedBacking), isTrue);
          cold(a); cold(b);
          await paint('saved-overview');
          expect(network, 0);
          expect(local.requests.every((entry) => entry.key == null && entry.headers == null && entry.progress), isTrue);
          expect(local.requests.map((entry) => entry.url).toSet(), {a,b,bad});
          expect(t.takeException(), isNull);
          for (final url in encoded.keys) {
            final (requests, results, reads, bytes) = local.counts(url);
            debugPrintSynchronously('C39_COVER_ROUTE $tag final-counts $url requests=$requests results=$results reads=$reads bytes=$bytes');
          }
          debugPrintSynchronously('C39_COVER_LIFECYCLE $tag ownerSame=${identical(fx.container.read(_ownerProvider), owner)} failedSave=1 successfulSave=1 sharedBacking=true http=$network');
        } finally {
          initialImage?.dispose(); pickedImage?.dispose();
          await t.pumpWidget(const SizedBox.shrink()); await t.pump();
          CachedNetworkImageProvider.defaultCacheManager = originalManager;
          imageCache..clear()..clearLiveImages();
          await t.runAsync(local.dispose);
          t.view.reset();
        }
      }, variant: TargetPlatformVariant.only(platform));
    }
  });
}
