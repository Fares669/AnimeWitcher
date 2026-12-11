import 'dart:ui' show SemanticsAction;

import 'package:animewitcher/shared/widgets/catalog_page.dart';
// Match the catalogue's Material facade.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'Catalogue retry: A short panel stays centered and operable from the keyboard',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 844);
      addTearDown(t.view.reset);
      var retries = 0;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CatalogBody(
              topInset: 56,
              errorMessage: 'تعذّر تحميل النتائج',
              itemCount: 0,
              itemBuilder: (_, _) => const SizedBox.shrink(),
              onRetry: () async {
                retries++;
              },
            ),
          ),
        ),
      );
      final retry = find.text('إعادة المحاولة');
      final bounds = t
          .getRect(find.byIcon(Icons.cloud_off_rounded))
          .expandToInclude(
            t.getRect(find.byWidgetPredicate((w) => w is FilledButton)),
          );
      expect(bounds.center.dx, closeTo(195, .1));
      expect(bounds.center.dy, closeTo((844 + 56) / 2, .1));
      final semantics = t.getSemantics(retry).getSemanticsData();
      expect(semantics.label, contains('إعادة المحاولة'));
      expect(semantics.hasAction(SemanticsAction.tap), isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      expect(retries, 1);
    },
  );
}
