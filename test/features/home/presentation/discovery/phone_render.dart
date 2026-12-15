import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/debug_shots.dart';
import '../../../../support/test_fonts.dart';

const phoneRegion = ValueKey('discovery-visual');

Future<void> useDiscoveryFonts(WidgetTester t) async {
  await t.runAsync(() async {
    await TestFonts.loadFamily(AppTheme.appFontFamily, [
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold'])
        'assets/fonts/readex_pro/ReadexPro-$weight.ttf',
    ]);
    await TestFonts.loadFamily('MaterialIcons', [
      TestFonts.materialFont('MaterialIcons-Regular.otf'),
    ]);
  });
}

/// Optional, unmodified Flutter renders of the synthetic route fixtures.
Future<void> captureDiscovery(WidgetTester t, String name) async {
  final output = debugShotDirectory();
  if (output == null) return;
  await t.runAsync(() async {
    final boundary = t.renderObject<RenderRepaintBoundary>(
      find.byKey(phoneRegion),
    );
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      final buffer = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File('${output.path}/$name.png').writeAsBytes(
        buffer.buffer.asUint8List(buffer.offsetInBytes, buffer.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  });
}
