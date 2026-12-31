import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/subsampling/src/subsampling_image_painter.dart';
import 'package:animewitcher/features/manga/reader/subsampling/subsampling_scale_image_view.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_page_image.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_continuous_reader.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:crypto/crypto.dart';
import 'package:file/local.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as pixel;
import 'package:super_sliver_list/super_sliver_list.dart';
import 'package:visibility_detector/visibility_detector.dart';

const _capture = ValueKey<String>('tile-reuse-capture');
const _red = [212, 40, 56, 255];
const _green = [20, 166, 76, 255];

void main() {
  group('reader tile reuse', skip: !Platform.isLinux, () {
    late Directory temp;
    setUp(() {
      temp = Directory.systemTemp.createTempSync('aw_reader_tile_reuse_');
    });
    tearDown(() async {
      await ffiImageDecoder.stop();
      temp.deleteSync(recursive: true);
    });

    testWidgets('C36 native continuous sparse splits keep crop, seams and progress', (tester) async {
      final visibility = VisibilityDetectorController.instance;
      final previousInterval = visibility.updateInterval;
      visibility.updateInterval = Duration.zero;
      tester.view.physicalSize = const Size(320, 240);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final wide = _source(temp, 200, 100);
      final portraitPixels = pixel.Image(width: 100, height: 160);
      pixel.fill(portraitPixels, color: pixel.ColorRgb8(36, 88, 216));
      final portrait = File('${temp.path}/portrait.png')
        ..writeAsBytesSync(pixel.encodePng(portraitPixels, level: 1));
      const portraitRgba = [36, 88, 216, 255];
      List<MangaPage> pages(int count) => [
        for (var i = 0; i < count; i++)
          MangaPage(
            index: i,
            imageUrl: i == 144
                ? wide.uri.toString()
                : i == 145
                ? portrait.uri.toString()
                : File('${temp.path}/missing-$i.png').uri.toString(),
          ),
      ];
      final initial = pages(1800);
      final dividers = <int, Widget>{
        0: const SizedBox(width: 48, child: Text('opening')),
        143: const SizedBox(width: 48, child: Text('seam-143')),
        144: const SizedBox(width: 48, child: Text('seam-144')),
      };
      final reports = <int>[];
      Widget reader(List<MangaPage> content) => _scene(
        const Size(320, 240),
        MangaContinuousReader(
          pages: content,
          initialPage: 143,
          scrollDirection: Axis.horizontal,
          reverse: false,
          controller: scroll,
          settings: const MangaReaderSettings(
            splitWidePages: true,
            showPageGaps: false,
            pagePreloadAmount: 4,
          ),
          sectionDividers: dividers,
          trailingPage: const SizedBox(width: 80, child: Text('tail')),
          onPageChanged: reports.add,
        ),
      );
      final listFinder = find.byType(SuperListView);
      SuperListView list() => tester.widget<SuperListView>(listFinder);
      int rows() => list().childrenDelegate.estimatedChildCount!;
      Finder row(int page, [String slice = 'full']) => find.byKey(
        ValueKey<String>('manga-continuous-$page-$page:$slice'),
      );
      Future<void> frames() async {
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          visibility.notifyNow();
        }
        await tester.pump();
      }
      Future<void> waitFor(bool Function() ready, String phase) async {
        for (var i = 0; i < 240; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 16));
          visibility.notifyNow();
          await tester.pump();
          if (ready()) return;
        }
        fail('C36 reader did not settle: $phase');
      }
      Future<void> jump(int index) async {
        list().listController!.jumpToItem(
          index: index,
          scrollController: scroll,
          alignment: 0,
        );
        await frames();
      }
      Future<String> half(
        int index,
        String slice,
        Rect crop,
        List<int> expected,
      ) async {
        await jump(index);
        final art = find.descendant(
          of: row(144, slice),
          matching: find.byType(MangaPageImage),
        );
        final paint = find.descendant(
          of: row(144, slice),
          matching: find.byType(SubsamplingImageRenderWidget),
        );
        await waitFor(() {
          if (art.evaluate().length != 1 ||
              paint.evaluate().length != 1) return false;
          if (tester.widget<MangaPageImage>(art).sourceRect != crop) {
            return false;
          }
          final renderer = tester.renderObject<RenderSubsamplingImage>(paint);
          return renderer.tilingEngine.tileMap.values
              .expand((grid) => grid)
              .any((tile) =>
                  tile.image?.width == 100 && tile.image?.height == 100);
        }, slice);
        await frames();
        expect(tester.getRect(art).overlaps(tester.getRect(listFinder)), isTrue);
        expect(tester.widget<MangaPageImage>(art).sourceRect, crop);
        final shot = await _shot(tester);
        _expectPixel(shot, 160, 120, expected);
        final bytes = shot.$2;
        return sha256.convert(bytes.buffer.asUint8List(
          bytes.offsetInBytes,
          bytes.lengthInBytes,
        )).toString();
      }
      Future<String> dragOntoPortrait({required bool checkProgress}) async {
        final viewport = tester.getRect(listFinder);
        final art = find.descendant(of: row(145), matching: find.byType(MangaPageImage));
        final paint = find.descendant(of: row(145), matching: find.byType(SubsamplingImageRenderWidget));
        bool ready() {
          if (art.evaluate().length != 1 || paint.evaluate().length != 1) return false;
          final box = tester.getRect(art);
          if (!box.contains(viewport.center) || box.intersect(viewport).width <= viewport.width * .6) return false;
          if (tester.widget<MangaPageImage>(art).sourceRect != null) return false;
          final renderer = tester.renderObject<RenderSubsamplingImage>(paint);
          final native = renderer.tilingEngine.tileMap.values.expand((grid) => grid).any((tile) => tile.image?.width == 100 && tile.image?.height == 160);
          return native && (!checkProgress || (reports.isNotEmpty && reports.last == 145));
        }
        final before = scroll.offset;
        final gesture = await tester.startGesture(Offset(viewport.right - 24, viewport.center.dy), timeStamp: Duration.zero);
        try {
          for (var i = 0; i < 5; i++) {
            await gesture.moveBy(const Offset(-52, 0), timeStamp: Duration(milliseconds: 80 * (i + 1)));
            await tester.pump(const Duration(milliseconds: 80));
            visibility.notifyNow();
            await tester.pump();
          }
          expect(scroll.offset, greaterThan(before));
          // Hold through pending native decode and actual visibility reports.
          await waitFor(ready, 'physical portrait${checkProgress ? " progress" : " warm-up"}');
        } finally {
          // Send a late stationary sample before release so the drag does
          // not accidentally turn into a fling beyond the target row.
          await gesture.moveBy(Offset.zero, timeStamp: const Duration(milliseconds: 700));
          await tester.pump(const Duration(milliseconds: 300));
          await gesture.up(timeStamp: const Duration(milliseconds: 1000));
        }
        await frames();
        await waitFor(ready, 'released portrait');
        final shot = await _shot(tester);
        _expectPixel(shot, 160, 120, portraitRgba);
        final bytes = shot.$2;
        return sha256.convert(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes)).toString();
      }
      try {
        await tester.pumpWidget(reader(initial));
        await waitFor(
          () => row(143).evaluate().length == 1 &&
              tester.getRect(row(143)).overlaps(tester.getRect(listFinder)),
          'physical resume',
        );
        if (rows() == 1804) {
          // If the native neighbour wasn't decoded in the preload region,
          // physically move onto its original, unsplit page.
          await jump(147);
        }
        await waitFor(() => rows() == 1805, 'native wide projection');
        await jump(145);
        expect(row(143), findsOneWidget);
        final warmLeft = await half(
          147, 'left', const Rect.fromLTWH(0, 0, 100, 100), _red,
        );
        final warmRight = await half(
          148, 'right', const Rect.fromLTWH(100, 0, 100, 100), _green,
        );
        expect(warmLeft, isNot(warmRight));
        await dragOntoPortrait(checkProgress: false);
        // Both decoder views are now warm. Compare actual progress without
        // depending on the asynchronous ordering of cold tile completion.
        await jump(145);
        reports.clear();
        expect(await half(
          147, 'left', const Rect.fromLTWH(0, 0, 100, 100), _red,
        ), warmLeft);
        expect(await half(
          148, 'right', const Rect.fromLTWH(100, 0, 100, 100), _green,
        ), warmRight);
        final portraitHash = await dragOntoPortrait(checkProgress: true);
        expect(reports.last, 145);
        expect(await half(
          147, 'left', const Rect.fromLTWH(0, 0, 100, 100), _red,
        ), warmLeft);
        final warmProgress = List<int>.of(reports);
        expect(warmProgress, contains(144));
        expect(warmProgress, contains(145));

        dividers[144] = const SizedBox(width: 48, child: Text('updated-144'));
        dividers[1800] = const SizedBox(width: 48, child: Text('appended-1800'));
        await tester.pumpWidget(reader([...initial, ...pages(1840).skip(1800)]));
        await frames();
        expect(rows(), 1846);
        await jump(146);
        expect(find.text('updated-144'), findsOneWidget);
        expect(await half(
          147, 'left', const Rect.fromLTWH(0, 0, 100, 100), _red,
        ), warmLeft);
        expect(await half(
          148, 'right', const Rect.fromLTWH(100, 0, 100, 100), _green,
        ), warmRight);
        // ignore: avoid_print
        print('C36_NATIVE_FRAME left=$warmLeft right=$warmRight portrait=$portraitHash progress=$warmProgress');
        expect(tester.takeException(), isNull);
      } finally {
        try {
          await tester.pumpWidget(const SizedBox.shrink());
          visibility.notifyNow();
          await tester.pump();
        } finally {
          visibility.updateInterval = previousInterval;
        }
      }
    });

    testWidgets('paged image keeps its decoded tile across resize and fit', (
      tester,
    ) async {
      final file = _source(temp, 2100, 1400);
      final page = MangaPage(index: 0, imageUrl: file.uri.toString());
      Size? nativeSize;
      Widget pageAt(Size viewport, {bool fillWidth = false}) => _scene(
        viewport,
        MangaPageImage(
          page: page,
          expand: true,
          settings: MangaReaderSettings(
            dualPageRotateToFit: true,
            scaleType: fillWidth
                ? MangaReaderScaleType.fitWidth
                : MangaReaderScaleType.fitScreen,
          ),
          onImageSize: (value) => nativeSize = value,
        ),
      );

      await tester.pumpWidget(pageAt(const Size(180, 180)));
      await _settleTiles(tester, 1);
      expect(nativeSize, const Size(2100, 1400));
      expect(_renderer(tester).rotation, 90);
      final first = _tiles(tester).single;
      _expectPixel(await _shot(tester), 90, 45, _red);
      _expectPixel(await _shot(tester), 90, 135, _green);

      await tester.pumpWidget(pageAt(const Size(240, 200)));
      await tester.pump(const Duration(milliseconds: 160));
      await _settleTiles(tester, 1);
      expect(_tiles(tester).single, same(first));
      expect(_renderer(tester).scale, closeTo(200 / 2100, 1e-8));
      _expectPixel(await _shot(tester), 120, 50, _red);
      _expectPixel(await _shot(tester), 120, 150, _green);

      await tester.pumpWidget(pageAt(const Size(240, 200), fillWidth: true));
      await _settleTiles(tester, 1);
      expect(_tiles(tester).single, same(first));
      expect(_renderer(tester).scale, closeTo(240 / 1400, 1e-8));
      final fit = await _shot(tester);
      _expectPixel(fit, 120, 50, _red);
      _expectPixel(fit, 120, 150, _green);
    });

    testWidgets('same cropped selection keeps pixels through rotation/reset', (
      tester,
    ) async {
      final file = _source(temp, 110, 80, border: 5);
      final controller = SubsamplingScaleImageViewController();
      addTearDown(controller.dispose);
      Widget pageAt(int rotation, Rect region) => _scene(
        const Size(180, 180),
        SubsamplingScaleImageView(
          image: FileImage(file),
          resolvedFilePath: file.path,
          rotation: rotation,
          cropBorders: true,
          srcRect: region,
          controller: controller,
        ),
      );
      const source = Rect.fromLTWH(25, 0, 50, 70);

      await tester.pumpWidget(pageAt(0, source));
      await _settleTiles(tester, 1);
      final first = _tiles(tester).single;
      for (final angle in [0, 90, 180, 270]) {
        await tester.pumpWidget(pageAt(angle, source));
        await _settleTiles(tester, 1);
        expect(_tiles(tester).single, same(first));
        final shot = await _shot(tester);
        final swapped = angle == 90 || angle == 270;
        final reversed = angle == 180 || angle == 270;
        _expectPixel(
          shot,
          swapped ? 90 : 65,
          swapped ? 65 : 90,
          reversed ? _green : _red,
        );
        _expectPixel(
          shot,
          swapped ? 90 : 115,
          swapped ? 115 : 90,
          reversed ? _red : _green,
        );
      }

      controller.setScaleAndCenter(
        controller.minScale * 2,
        const Offset(25, 35),
      );
      await tester.pump();
      expect(_tiles(tester).single, same(first));
      controller.resetScaleAndCenter();
      await _settleTiles(tester, 1);
      expect(_tiles(tester).single, same(first));

      // Changing the actual source region is not a transform-only update.
      await tester.pumpWidget(pageAt(0, const Rect.fromLTWH(50, 0, 40, 70)));
      await _settleTiles(tester, 1);
      final replacement = _tiles(tester).single;
      expect(replacement, isNot(same(first)));
      expect(replacement.width, 40);
      expect(replacement.height, 70);
      _expectPixel(await _shot(tester), 90, 90, _green);
    });

    testWidgets('resize waits for the replacement file dimensions', (
      tester,
    ) async {
      final original = _source(temp, 110, 80);
      final replacement = _source(temp, 300, 180, name: 'replacement.png');
      final cache = _BlockedFileCache();
      final url = 'https://fixture.invalid/${temp.path.split('/').last}.png';
      final nextProvider = CachedNetworkImageProvider(url, cacheManager: cache);
      Size? ready;
      Widget pageAt(Size viewport, ImageProvider<Object> provider) => _scene(
        viewport,
        SubsamplingScaleImageView(
          image: provider,
          onImageLoaded: (width, height) {
            ready = Size(width.toDouble(), height.toDouble());
          },
        ),
      );

      await tester.pumpWidget(
        pageAt(const Size(180, 180), FileImage(original)),
      );
      await _settleTiles(tester, 1);
      expect(ready, const Size(110, 80));

      ready = null;
      await tester.pumpWidget(pageAt(const Size(240, 180), nextProvider));
      expect(cache.lookups, 1);
      await tester.pump(const Duration(milliseconds: 200));
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(ready, isNull, reason: 'A resize must not decode the old file');
      expect(find.byType(SubsamplingImageRenderWidget), findsNothing);

      cache.response.complete(
        FileInfo(
          const LocalFileSystem().file(replacement.path),
          FileSource.Cache,
          DateTime(2030),
          url,
        ),
      );
      await _settleTiles(tester, 1);
      expect(ready, const Size(300, 180));
      expect(_tiles(tester).single.width, 300);
      final shot = await _shot(tester);
      _expectPixel(shot, 60, 90, _red);
      _expectPixel(shot, 180, 90, _green);
    });

    testWidgets('cold split views share only their pending cache lookup', (tester) async {
      const stock = bool.fromEnvironment('CYCLE22_READER_LOOKUP_BASELINE');
      final file = _source(temp, 110, 80);
      final cache = _LookupGateCache();
      final url = 'https://fixture.invalid/${temp.path.split('/').last}-split.png';
      final key = '$url:variant';
      CachedNetworkImageProvider provider() => CachedNetworkImageProvider(
        url, cacheKey: key, cacheManager: cache,
        headers: const {'Referer': 'https://fixture.invalid'},
      );
      await tester.pumpWidget(_croppedViews([provider(), provider()], [_leftHalf, _rightHalf]));
      await tester.pump();
      expect(cache.keys, List.filled(stock ? 2 : 1, key));
      // ignore: avoid_print
      print('split_lookup pending=${cache.keys.length}');
      cache.finishLookups(_cachedInfo(file, url));
      await _settleViews(tester, 2);
      expect(cache.streams, isEmpty);
      final shot = await _shot(tester);
      _expectPixel(shot, 60, 80, _red);
      _expectPixel(shot, 180, 80, _green);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('shared lookup retirement and misses keep per-view source ownership', (tester) async {
      const stock = bool.fromEnvironment('CYCLE22_READER_LOOKUP_BASELINE');
      final file = _source(temp, 110, 80);
      final replacement = _source(temp, 110, 80, horizontal: true, name: 'retired-replacement.png');
      final cache = _LookupGateCache();
      final base = 'https://fixture.invalid/${temp.path.split('/').last}';
      const headers = {'Referer': 'https://fixture.invalid'};
      CachedNetworkImageProvider provider(String url) => CachedNetworkImageProvider(
        url, cacheKey: '$url:variant', cacheManager: cache, headers: headers,
      );
      final first = '$base-retire.png';
      await tester.pumpWidget(_croppedViews([provider(first), provider(first)], [_leftHalf, _rightHalf]));
      await tester.pump();
      expect(cache.keys, hasLength(stock ? 2 : 1));
      // Retire one view to a different local source while its lookup is pending.
      await tester.pumpWidget(_croppedViews([FileImage(replacement), provider(first)], [_leftHalf, _rightHalf]));
      await tester.pump();
      expect(find.descendant(of:find.byKey(const ValueKey('lookup-view-1')), matching:find.byType(SubsamplingImageRenderWidget)), findsNothing);
      cache.streamResult = _cachedInfo(file, first);
      cache.finishLookups(null);
      await _settleViews(tester, 2);
      expect(cache.streams.map((s) => (s.$1, s.$2, s.$4)), [(first, '$first:variant', true)]);
      expect(cache.streams.single.$3, headers);
      final retired = await _shot(tester);
      _expectPixel(retired, 60, 40, _red);
      _expectPixel(retired, 60, 120, _green);
      _expectPixel(retired, 180, 40, _green);
      _expectPixel(retired, 180, 120, _green);

      // With two current consumers, a cache miss still runs two independent
      // file-stream subscriptions carrying their original request details.
      final oldTiles = tester.renderObjectList<RenderSubsamplingImage>(find.byType(SubsamplingImageRenderWidget)).map((r)=>r.tilingEngine.baseTiles.single.image).toList();
      final next = '$base-both-miss.png';
      await tester.pumpWidget(_croppedViews([provider(next), provider(next)], [_rightHalf, _leftHalf]));
      await tester.pump();
      expect(find.byType(SubsamplingImageRenderWidget), findsNothing);
      expect(cache.keys, hasLength(stock ? 4 : 2));
      cache.streamResult = _cachedInfo(file, next);
      cache.finishLookups(null);
      await _settleViews(tester, 2);
      final nextTiles = tester.renderObjectList<RenderSubsamplingImage>(find.byType(SubsamplingImageRenderWidget)).map((r)=>r.tilingEngine.baseTiles.single.image).toList();
      for (var i = 0; i < nextTiles.length; i++) {
        expect(nextTiles[i], isNot(same(oldTiles[i])));
      }
      expect(cache.streams.map((s) => (s.$1, s.$2, s.$4)), [
        (first, '$first:variant', true),
        (next, '$next:variant', true),
        (next, '$next:variant', true),
      ]);
      for (final stream in cache.streams) {
        expect(stream.$3, headers);
      }
      final missed = await _shot(tester);
      _expectPixel(missed, 60, 40, _green);
      _expectPixel(missed, 60, 120, _green);
      _expectPixel(missed, 180, 40, _red);
      _expectPixel(missed, 180, 120, _red);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('failed lookup retires and exact manager and key keep separate results', (tester) async {
      const stock = bool.fromEnvironment('CYCLE22_READER_LOOKUP_BASELINE');
      final file = _source(temp, 110, 80);
      final otherFile = _source(temp, 110, 80, horizontal: true, name: 'other-manager.png');
      final a = _LookupGateCache();
      final b = _LookupGateCache();
      final url = 'https://fixture.invalid/${temp.path.split('/').last}-separate.png';
      final key = '$url:one';
      final otherKey = '$url:two';
      CachedNetworkImageProvider provider(_LookupGateCache manager, String cacheKey) =>
          CachedNetworkImageProvider(url, cacheKey: cacheKey, cacheManager: manager);
      await tester.pumpWidget(_croppedViews([provider(a, key), provider(a, key)], [_leftHalf, _rightHalf]));
      await tester.pump();
      final before = stock ? 2 : 1;
      expect(a.keys, List.filled(before, key));
      // Error from a retired pair cannot become a negative cache or affect
      // later source owners. Each actual waiter handles its own failure.
      await tester.pumpWidget(const SizedBox.shrink());
      a.failLookups();
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(_croppedViews([
        provider(a, key), provider(a, otherKey), provider(b, key),
      ], [_leftHalf, _leftHalf, _leftHalf]));
      await tester.pump();
      expect(a.keys.skip(before), unorderedEquals([key, otherKey]));
      expect(b.keys, [key]);
      a.finishLookups(_cachedInfo(file, url));
      b.finishLookups(_cachedInfo(otherFile, url));
      await _settleViews(tester, 3);
      expect(a.streams, isEmpty);
      expect(b.streams, isEmpty);
      final separate = await _shot(tester);
      _expectPixel(separate, 40, 120, _red);
      _expectPixel(separate, 120, 120, _red);
      _expectPixel(separate, 200, 120, _green);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('continuous tall page still paints the later tile', (
      tester,
    ) async {
      final file = _source(temp, 720, 4600, horizontal: true);
      final page = MangaPage(index: 0, imageUrl: file.uri.toString());
      // Both real decoder tiles (y=0..4096 and y=4096..4600) are in view.
      await tester.pumpWidget(
        _scene(const Size(90, 575), MangaPageImage(page: page)),
      );
      await _settleTiles(tester, 2);
      final before = _tiles(tester);
      final shot = await _shot(tester);
      _expectPixel(shot, 45, 100, _red);
      _expectPixel(shot, 45, 550, _green);
      await tester.pumpWidget(
        _scene(const Size(80, 560), MangaPageImage(page: page)),
      );
      await tester.pump(const Duration(milliseconds: 160));
      await _settleTiles(tester, 2);
      final after = _tiles(tester);
      expect(after[0], same(before[0]));
      expect(after[1], same(before[1]));
      final resized = await _shot(tester);
      _expectPixel(resized, 40, 100, _red);
      _expectPixel(resized, 40, 514, _green);
    });
  });
}

Widget _scene(Size size, Widget page) => MaterialApp(
  home: Scaffold(
    backgroundColor: Colors.black,
    body: Center(
      child: RepaintBoundary(
        key: _capture,
        child: SizedBox.fromSize(size: size, child: page),
      ),
    ),
  ),
);

File _source(
  Directory temp,
  int width,
  int height, {
  int border = 0,
  bool horizontal = false,
  String name = 'fixture.png',
}) {
  final img = pixel.Image(width: width, height: height);
  if (border > 0) pixel.fill(img, color: pixel.ColorRgb8(255, 255, 255));
  for (final (first, color) in [(true, _red), (false, _green)]) {
    pixel.fillRect(
      img,
      x1: !horizontal && !first ? width ~/ 2 : border,
      y1: horizontal && !first ? height ~/ 2 : border,
      x2: !horizontal && first ? width ~/ 2 - 1 : width - border - 1,
      y2: horizontal && first ? height ~/ 2 - 1 : height - border - 1,
      color: pixel.ColorRgb8(color[0], color[1], color[2]),
    );
  }
  return File('${temp.path}/$name')
    ..writeAsBytesSync(pixel.encodePng(img, level: 1));
}

RenderSubsamplingImage _renderer(WidgetTester tester) =>
    tester.renderObject<RenderSubsamplingImage>(
      find.byType(SubsamplingImageRenderWidget),
    );

List<ui.Image> _tiles(WidgetTester tester) => [
  for (final grid in _renderer(tester).tilingEngine.tileMap.values)
    for (final tile in grid)
      if (tile.image case final ui.Image image) image,
];

Future<void> _settleTiles(WidgetTester tester, int expected) async {
  for (var i = 0; i < 80; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
    await tester.pump(const Duration(milliseconds: 16));
    if (find.byType(SubsamplingImageRenderWidget).evaluate().isNotEmpty &&
        _tiles(tester).length == expected) {
      // Settle the post-layout auto-rotation and any already requested pixels.
      for (var j = 0; j < 4; j++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 8)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      if (_tiles(tester).length == expected) return;
    }
  }
  fail('Reader did not finish loading its tiles');
}

Future<(int, ByteData)> _shot(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_capture),
  );
  final result = await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      return (
        image.width,
        (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!,
      );
    } finally {
      image.dispose();
    }
  });
  return result!;
}

void _expectPixel((int, ByteData) shot, int x, int y, List<int> rgba) {
  final (width, pixels) = shot;
  final offset = (y * width + x) * 4;
  expect(
    List<int>.generate(4, (channel) => pixels.getUint8(offset + channel)),
    rgba,
  );
}

class _BlockedFileCache extends Fake implements BaseCacheManager {
  final response = Completer<FileInfo?>();
  int lookups = 0;

  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) {
    lookups++;
    return response.future;
  }
}

const _leftHalf = Rect.fromLTWH(0, 0, 55, 80);
const _rightHalf = Rect.fromLTWH(55, 0, 55, 80);

Widget _croppedViews(List<ImageProvider<Object>> providers, List<Rect> regions) =>
    _scene(const Size(240, 160), Row(children: [
      for (var i = 0; i < providers.length; i++)
        Expanded(child: SubsamplingScaleImageView(
          key: ValueKey('lookup-view-$i'), image: providers[i], srcRect: regions[i],
        )),
    ]));

FileInfo _cachedInfo(File file, String url) => FileInfo(
  const LocalFileSystem().file(file.path), FileSource.Cache, DateTime(2030), url,
);

Future<void> _settleViews(WidgetTester tester, int count) async {
  for (var i = 0; i < 100; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8)));
    await tester.pump(const Duration(milliseconds: 16));
    final views = tester.renderObjectList<RenderSubsamplingImage>(
      find.byType(SubsamplingImageRenderWidget),
    ).toList();
    if (views.length == count &&
        views.every((view) => view.tilingEngine.isBaseLayerReady())) {
      await tester.pump();
      return;
    }
  }
  fail('Reader did not finish loading split views');
}

class _LookupGateCache extends Fake implements BaseCacheManager {
  final keys = <String>[];
  final pending = <Completer<FileInfo?>>[];
  final streams = <(String, String?, Map<String, String>?, bool)>[];
  FileInfo? streamResult;

  @override
  Future<FileInfo?> getFileFromCache(String key, {bool ignoreMemCache = false}) {
    keys.add(key);
    final response = Completer<FileInfo?>();
    pending.add(response);
    return response.future;
  }

  void finishLookups(FileInfo? value) {
    for (final response in pending) {
      if (!response.isCompleted) response.complete(value);
    }
  }

  void failLookups() {
    for (final response in pending) {
      if (!response.isCompleted) response.completeError(StateError('retired lookup'));
    }
  }

  @override
  Stream<FileResponse> getFileStream(String url, {String? key,
      Map<String, String>? headers, bool withProgress = false}) {
    streams.add((url, key, headers, withProgress));
    return Stream<FileResponse>.value(streamResult!);
  }
}
