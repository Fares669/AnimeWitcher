import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/subsampling/ffi_image_decoder.dart';
import 'package:animewitcher/features/manga/reader/subsampling/src/subsampling_image_painter.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_webtoon_reader.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as pixel;
import 'package:visibility_detector/visibility_detector.dart';

const _capture = ValueKey('tile-retention-image');
const _pageCount = 36;
const _height = 240.0;
Finder _row(int id) =>
    find.byKey(ValueKey('manga-webtoon-$id-$id'), skipOffstage: false);
Finder _rowRenderer(int id) => find.descendant(
  skipOffstage: false,
  of: _row(id),
  matching: find.byType(SubsamplingImageRenderWidget, skipOffstage: false),
);
ui.Image? _tile(WidgetTester tester, int id) {
  final f = _rowRenderer(id);
  if (f.evaluate().isEmpty) return null;
  final renderer = tester.renderObject<RenderSubsamplingImage>(f);
  final tiles = renderer.tilingEngine.baseTiles;
  return tiles.length == 1 ? tiles.single.image : null;
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() condition) async {
  for (var frame = 0; frame < 100; frame++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
    await tester.pump(const Duration(milliseconds: 16));
    if (condition()) return;
  }
  fail('reader did not admit its visible native tile');
}

Future<int> _digest(WidgetTester tester, ui.Image image) async =>
    (await tester.runAsync(() async {
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!.buffer.asUint8List();
      var h = 0;
      for (final byte in bytes) {
        h = (h * 31 + byte) % 1000000007;
      }
      return h;
    }))!;

void main() {
  testWidgets(
    'kept Webtoon layouts bound distant native tiles and resume real images',
    (tester) async {
      final visibility = VisibilityDetectorController.instance;
      final previous = visibility.updateInterval;
      visibility.updateInterval = Duration.zero;
      final dir = Directory.systemTemp.createTempSync('reader-retained-tiles');
      addTearDown(() async {
        visibility.updateInterval = previous;
        await ffiImageDecoder.stop();
        dir.deleteSync(recursive: true);
      });
      final source = pixel.Image(width: 64, height: 120);
      pixel.fillRect(
        source,
        x1: 0,
        y1: 0,
        x2: 63,
        y2: 59,
        color: pixel.ColorRgb8(214, 17, 40),
      );
      pixel.fillRect(
        source,
        x1: 0,
        y1: 60,
        x2: 63,
        y2: 119,
        color: pixel.ColorRgb8(14, 183, 45),
      );
      final png = pixel.encodePng(source, level: 1);
      final pages = [
        for (var i = 0; i < _pageCount; i++)
          MangaPage(
            index: i,
            imageUrl: (File(
              '${dir.path}/$i.png',
            )..writeAsBytesSync(png)).uri.toString(),
          ),
      ];
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final callbacks = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: RepaintBoundary(
              key: _capture,
              child: SizedBox(
                width: 128,
                height: _height,
                child: MangaWebtoonReader(
                  pages: pages,
                  initialPage: 0,
                  onPageChanged: callbacks.add,
                  controller: scroll,
                  settings: const MangaReaderSettings(
                    showPageGaps: false,
                    pagePreloadAmount: 3,
                    webtoonSidePadding: 0,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpUntil(tester, () => _tile(tester, 0) != null);
      final startSize = tester.getSize(_rowRenderer(0));
      final startDigest = await _digest(tester, _tile(tester, 0)!);
      for (var i = 1; i <= 29; i++) {
        scroll.jumpTo(_height * i);
        await _pumpUntil(
          tester,
          () =>
              _tile(tester, i) != null &&
              _row(i).hitTestable().evaluate().isNotEmpty,
        );
      }
      await tester.pump();
      final keptLayouts = [
        for (var i = 0; i <= 29; i++)
          if (_rowRenderer(i).evaluate().isNotEmpty) i,
      ];
      final loadedTiles = [
        for (var i = 0; i <= 29; i++)
          if (_tile(tester, i) != null) i,
      ];
      expect(keptLayouts.length, 30);
      expect(loadedTiles.length, lessThan(18));
      expect(loadedTiles, isNot(contains(0)));
      expect(_tile(tester, 29), isNotNull);
      expect(_tile(tester, 27), isNotNull);
      expect(scroll.offset, _height * 29);
      // A return to a retired page recreates only its tile; the geometry and
      // selected progress have no placeholder-height correction.
      scroll.jumpTo(0);
      await _pumpUntil(
        tester,
        () =>
            _tile(tester, 0) != null &&
            _row(0).hitTestable().evaluate().isNotEmpty,
      );
      expect(scroll.offset, 0);
      await tester.pump();
      expect(tester.getSize(_rowRenderer(0)), startSize);
      expect(await _digest(tester, _tile(tester, 0)!), startDigest);
      expect(callbacks.last, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: !Platform.isLinux,
  );
}
