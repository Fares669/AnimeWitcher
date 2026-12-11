import 'dart:io';

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/foundation_privacy_journey.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await font.load();
    final icons = FontLoader('MaterialIcons');
    icons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  testWidgets(
    'Arabic privacy draft at phone size has the reviewed composition',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 650);
      addTearDown(t.view.reset);
      await openPrivacy(t, scale: 1.4);
      await t.tap(find.text(favoritesLabel));
      await t.pumpAndSettle();
      expect(t.widget<Switch>(find.byType(Switch).first).value, isFalse);
      await expectLater(
        find.byKey(const ValueKey('privacy-canvas')),
        matchesGoldenFile('goldens/privacy_draft_ar_390x650.png'),
      );
    },
    skip: !Platform.isLinux,
  );
}
