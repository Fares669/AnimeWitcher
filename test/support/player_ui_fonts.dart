import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Both sides of a player screenshot use the shipped typefaces and actual
/// Material glyphs (including the Close and offline progress controls).
Future<void> loadPlayerUiFonts(WidgetTester tester) async {
  await tester.runAsync(() async {
    final text = FontLoader('Readex Pro');
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      text.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await text.load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
}
