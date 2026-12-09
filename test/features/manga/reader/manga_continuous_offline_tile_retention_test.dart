import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/subsampling/ffi_image_decoder.dart';
import 'package:animewitcher/features/manga/reader/subsampling/src/subsampling_image_painter.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_continuous_reader.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_retention_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as pixel;
import 'package:super_sliver_list/super_sliver_list.dart';
import 'package:visibility_detector/visibility_detector.dart';

const _stockComparison = bool.fromEnvironment('READER08_STOCK_COMPARISON');
const _width = 128.0;
const _height = 240.0;
const _viewport = ValueKey('continuous-offline-tile-viewport');

Finder _row(int page) => find.byKey(
  ValueKey<String>('manga-continuous-$page-$page:full'),
  skipOffstage: false,
);

Finder _rowRenderer(int page) => find.descendant(
  skipOffstage: false,
  of: _row(page),
  matching: find.byType(SubsamplingImageRenderWidget, skipOffstage: false),
);

Finder _list() => find.byType(SuperListView, skipOffstage: false);

ui.Image? _tile(WidgetTester tester, int page) {
  final finder = _rowRenderer(page);
  if (finder.evaluate().isEmpty) return null;
  final renderer = tester.renderObject<RenderSubsamplingImage>(finder);
  final tiles = renderer.tilingEngine.baseTiles;
  return tiles.length == 1 ? tiles.single.image : null;
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() condition) async {
  for (var frame = 0; frame < 130; frame++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 16));
    if (condition()) return;
  }
  fail('continuous reader did not settle the expected mounted native tile');
}

Future<void> _jump(
  WidgetTester tester,
  ScrollController scroll,
  int page,
) async {
  final list = tester.widget<SuperListView>(_list());
  list.listController!.jumpToItem(
    index: page,
    scrollController: scroll,
    alignment: 0,
  );
  await _pumpUntil(
    tester,
    () =>
        _tile(tester, page) != null &&
        _row(page).hitTestable().evaluate().isNotEmpty,
  );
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

List<MangaPage> _pngPages(Directory dir, int count, {int height = 120}) {
  final source = pixel.Image(width: 64, height: height);
  pixel.fillRect(
    source,
    x1: 0,
    y1: 0,
    x2: 63,
    y2: height ~/ 2 - 1,
    color: pixel.ColorRgb8(214, 17, 40),
  );
  pixel.fillRect(
    source,
    x1: 0,
    y1: height ~/ 2,
    x2: 63,
    y2: height - 1,
    color: pixel.ColorRgb8(14, 183, 45),
  );
  final png = pixel.encodePng(source, level: 1);
  return [
    for (var page = 0; page < count; page++)
      MangaPage(
        index: page,
        imageUrl: (File(
          '${dir.path}/$page.png',
        )..writeAsBytesSync(png)).uri.toString(),
      ),
  ];
}

void _readerTest(
  String name,
  Future<void> Function(WidgetTester tester, Directory images) run,
) {
  testWidgets(name, (tester) async {
    final dir = Directory.systemTemp.createTempSync(
      'continuous-offline-retention',
    );
    final visibility = VisibilityDetectorController.instance;
    final previous = visibility.updateInterval;
    visibility.updateInterval = Duration.zero;
    try {
      await run(tester, dir);
    } finally {
      try {
        await tester.pumpWidget(const SizedBox.shrink());
        visibility.notifyNow();
        await tester.pump();
      } finally {
        visibility.updateInterval = previous;
        await tester.runAsync(ffiImageDecoder.stop);
        dir.deleteSync(recursive: true);
      }
    }
  }, skip: !Platform.isLinux);
}

Widget _reader({
  required List<MangaPage> pages,
  required ScrollController scroll,
  required ValueChanged<int> onPageChanged,
  required MangaReaderSettings settings,
  Axis axis = Axis.vertical,
  bool doublePage = false,
}) => MaterialApp(
  home: Center(
    child: SizedBox(
      key: _viewport,
      width: _width,
      height: _height,
      child: MangaContinuousReader(
        pages: pages,
        controller: scroll,
        initialPage: 0,
        scrollDirection: axis,
        reverse: false,
        settings: settings,
        doublePage: doublePage,
        onPageChanged: onPageChanged,
      ),
    ),
  ),
);

const _settings = MangaReaderSettings(
  showPageGaps: false,
  webtoonSidePadding: 0,
  pagePreloadAmount: 3,
);

void main() {
  _readerTest(
    'vertical continuous offline tiles retire at distance and restore exact pixels',
    (tester, dir) async {
      final pages = _pngPages(dir, 36);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final selected = <int>[];
      await tester.pumpWidget(
        _reader(
          pages: pages,
          scroll: scroll,
          onPageChanged: selected.add,
          settings: _settings,
        ),
      );
      await _pumpUntil(tester, () => _tile(tester, 0) != null);

      final originalSize = tester.getSize(_rowRenderer(0));
      final originalDigest = await _digest(tester, _tile(tester, 0)!);
      ui.Image? warmNeighbor;
      for (var page = 1; page <= 29; page++) {
        await _jump(tester, scroll, page);
        if (page == 27) warmNeighbor = _tile(tester, page);
      }
      await _pumpUntil(
        tester,
        () => selected.isNotEmpty && selected.last == 29,
      );
      await tester.pump(const Duration(milliseconds: 16));
      final layoutCount = [
        for (var page = 0; page <= 29; page++)
          if (_rowRenderer(page).evaluate().isNotEmpty) page,
      ].length;
      final loaded = [
        for (var page = 0; page <= 29; page++)
          if (_tile(tester, page) != null) page,
      ];
      final endpoint = scroll.offset;
      expect(layoutCount, 30);
      if (_stockComparison) {
        expect(loaded, hasLength(30));
        expect(loaded, contains(0));
      } else {
        expect(loaded.length, lessThan(18));
        expect(loaded, isNot(contains(0)));
      }
      expect(loaded, containsAll([27, 29]));
      expect(identical(_tile(tester, 27), warmNeighbor), isTrue);

      await _jump(tester, scroll, 0);
      await _pumpUntil(tester, () => selected.last == 0);
      final restoredSize = tester.getSize(_rowRenderer(0));
      final restoredDigest = await _digest(tester, _tile(tester, 0)!);
      expect(restoredSize, originalSize);
      expect(restoredDigest, originalDigest);
      expect(scroll.offset, 0);
      expect(tester.takeException(), isNull);
      print(
        'READER08_RESULT ${jsonEncode({
          'keptLayouts': layoutCount,
          'loadedTilesAt29': loaded.length,
          'warmNeighborSameImage': true,
          'endpointOffset': endpoint,
          'returnedOffset': scroll.offset,
          'size': [restoredSize.width, restoredSize.height],
          'digest': restoredDigest,
          'progress': selected,
        })}',
      );
    },
  );

  _readerTest(
    'visible short offline rows stay loaded outside the warm radius',
    (tester, dir) async {
      final pages = _pngPages(dir, 17, height: 6);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _reader(
          pages: pages,
          scroll: scroll,
          onPageChanged: (_) {},
          settings: _settings,
        ),
      );
      await _pumpUntil(tester, () => _tile(tester, 16) != null);
      final viewport = tester.getRect(
        find.byKey(_viewport, skipOffstage: false),
      );
      expect(_tile(tester, 0), isNotNull);
      expect(tester.getRect(_rowRenderer(16)).overlaps(viewport), isTrue);
      expect(scroll.offset, 0);
    },
  );

  for (final mode in ['horizontal', 'split', 'double']) {
    _readerTest('retains the original $mode layout and file image path', (
      tester,
      dir,
    ) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _reader(
          pages: _pngPages(dir, 4),
          scroll: scroll,
          onPageChanged: (_) {},
          axis: mode == 'horizontal' ? Axis.horizontal : Axis.vertical,
          doublePage: mode == 'double',
          settings: _settings.copyWith(splitWidePages: mode == 'split'),
        ),
      );
      await tester.pump();
      expect(
        find.byType(MangaReaderRetainedPage, skipOffstage: false),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  }
}
