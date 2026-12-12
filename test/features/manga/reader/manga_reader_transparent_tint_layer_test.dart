import 'dart:typed_data';
import 'dart:ui' show ColorSpace, ImageByteFormat;

import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_filter_layer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show ColorFilterLayer, RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';

const _capture = ValueKey<String>('synthetic-reader-filter-capture');
const _width = 12;
const _height = 8;
const _swatches = Stack(
  fit: StackFit.expand,
  children: [
    Positioned(
      left: 0,
      top: 0,
      width: 4,
      height: 8,
      child: ColoredBox(color: Color(0xFF476789)),
    ),
    Positioned(
      left: 4,
      top: 0,
      width: 4,
      height: 8,
      child: ColoredBox(color: Color(0x8071C0E0)),
    ),
    // The remaining four columns are fully transparent.
  ],
);

typedef _Capture = ({Uint8List rgba, int filterLayers, ColorSpace colorSpace});

Future<_Capture> _sample(WidgetTester tester, Widget content) async {
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.rtl,
      child: Align(
        alignment: Alignment.topLeft,
        child: RepaintBoundary(
          key: _capture,
          child: SizedBox(
            width: _width.toDouble(),
            height: _height.toDouble(),
            child: content,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final target = find.byKey(_capture);
  final layerCount = tester
      .layerListOf(target)
      .whereType<ColorFilterLayer>()
      .length;
  final boundary = tester.renderObject<RenderRepaintBoundary>(target);
  final result = await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final rgba = (await image.toByteData(format: ImageByteFormat.rawRgba))!;
      return (
        rgba: rgba.buffer.asUint8List(rgba.offsetInBytes, rgba.lengthInBytes),
        filterLayers: layerCount,
        colorSpace: image.colorSpace,
      );
    } finally {
      image.dispose();
    }
  });
  return result!;
}

int _byteDifference(Uint8List first, Uint8List second) {
  expect(first, hasLength(second.length));
  return Iterable<int>.generate(first.length)
      .where((i) => first[i] != second[i])
      .length;
}

void main() {
  testWidgets(
    'R10K-054 zero-opacity normal tint has no compositor layer and identical pixels',
    (tester) async {
      final unfiltered = await _sample(
        tester,
        const MangaReaderFilterLayer(
          settings: MangaReaderSettings(),
          child: _swatches,
        ),
      );
      final transparent = await _sample(
        tester,
        const MangaReaderFilterLayer(
          settings: MangaReaderSettings(
            colorFilter: true,
            colorFilterValue: 0x0024FEC2,
          ),
          child: _swatches,
        ),
      );
      final differences = _byteDifference(unfiltered.rgba, transparent.rgba);
      debugPrint(
        'reader_zero_alpha_tint layers=${transparent.filterLayers} '
        'differentBytes=$differences bytes=${transparent.rgba.length} '
        'colorSpace=${transparent.colorSpace}',
      );
      expect(unfiltered.rgba, hasLength(_width * _height * 4));
      expect(
        [
          for (final x in [1, 5, 9]) unfiltered.rgba[(4 * _width + x) * 4 + 3],
        ],
        [255, 128, 0],
      );
      expect(transparent.colorSpace, unfiltered.colorSpace);
      expect(differences, 0);
      expect(transparent.filterLayers, unfiltered.filterLayers);
      expect(transparent.filterLayers, 0);
    },
  );

  testWidgets(
    'R10K-055 control: nonzero normal tint and a different blend still use their native filter',
    (tester) async {
      final unfiltered = await _sample(tester, _swatches);
      for (final (argb, blend, nativeMode) in [
        (0x8024FEC2, MangaReaderColorBlend.normal, BlendMode.srcATop),
        (0x0024FEC2, MangaReaderColorBlend.multiply, BlendMode.multiply),
      ]) {
        final actual = await _sample(
          tester,
          MangaReaderFilterLayer(
            settings: MangaReaderSettings(
              colorFilter: true,
              colorFilterValue: argb,
              colorFilterMode: blend,
            ),
            child: _swatches,
          ),
        );
        final native = await _sample(
          tester,
          ColorFiltered(
            colorFilter: ColorFilter.mode(Color(argb), nativeMode),
            child: _swatches,
          ),
        );
        expect(actual.filterLayers, 1, reason: blend.name);
        expect(actual.colorSpace, native.colorSpace, reason: blend.name);
        expect(
          _byteDifference(actual.rgba, native.rgba),
          0,
          reason: blend.name,
        );
        if (blend == MangaReaderColorBlend.normal) {
          expect(_byteDifference(actual.rgba, unfiltered.rgba), greaterThan(0));
        }
      }
    },
  );
}
