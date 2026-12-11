import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:flutter/foundation.dart' show Key;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'debug_shots.dart';
import 'test_fonts.dart';

/// Load the production typefaces in headless RTL phone fixtures.
Future<void> loadArabicSurfaceFonts() async {
  await TestFonts.loadFamily(AppTheme.appFontFamily, [
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold'])
      'assets/fonts/readex_pro/ReadexPro-$weight.ttf',
  ]);
  await TestFonts.loadFamily('MaterialIcons', [
    TestFonts.materialFont('MaterialIcons-Regular.otf'),
  ]);
}

/// Export only the requested test boundary with synthetic data.
Future<void> captureArabicSurface(
  WidgetTester t,
  Key boundary,
  String name,
) async {
  final dir = debugShotDirectory();
  if (dir == null) return;
  await t.runAsync(() async {
    final image = await t
        .renderObject<RenderRepaintBoundary>(find.byKey(boundary))
        .toImage(pixelRatio: 2);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('${dir.path}/$name.png').writeAsBytesSync(
        bytes!.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  });
}
