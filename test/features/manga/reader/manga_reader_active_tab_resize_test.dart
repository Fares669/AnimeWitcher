import 'dart:ui' show Tristate;

import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_settings_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _font = 'Readex Pro';
Finder _tab(String key) =>
    find.byKey(ValueKey<String>('manga-reader-panel-tab-$key'));

Finder _tabStrip() => find.ancestor(
  of: _tab('filter'),
  matching: find.byWidgetPredicate(
    (w) => w is SingleChildScrollView && w.scrollDirection == Axis.horizontal,
  ),
);

class _PanelFixture {
  final settings = ValueNotifier(const MangaReaderSettings());
  int calls = 0;

  Future<void> pump(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(settings.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(fontFamily: _font),
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: MediaQuery.withClampedTextScaling(
            minScaleFactor: 2.5,
            maxScaleFactor: 2.5,
            child: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: ValueListenableBuilder<MangaReaderSettings>(
                  valueListenable: settings,
                  builder: (context, value, _) => MangaReaderSettingsPanel(
                    settings: value,
                    mode: MangaReaderMode.pagedRtl,
                    doublePage: false,
                    onMode: (_) => calls++,
                    onDoublePage: (_) => calls++,
                    onUpdate: (_) => calls++,
                    onOpenAllSettings: () => calls++,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }
}

void main() {
  setUpAll(() async {
    final font = FontLoader(_font);
    for (final weight in ['Regular', 'SemiBold', 'Bold']) {
      font.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await font.load();
  });

  testWidgets(
    'R10K-052 active Arabic Filter tab remains completely visible when the Reader sheet narrows',
    (tester) async {
      final fixture = _PanelFixture();
      await fixture.pump(tester, const Size(680, 640));
      expect(_tabStrip(), findsNothing);
      final filter = _tab('filter');
      expect(filter.hitTestable(), findsOneWidget);
      await tester.tap(filter);
      await tester.pumpAndSettle();
      expect(find.text('سطوع مخصص'), findsOneWidget);

      tester.view.physicalSize = const Size(280, 640);
      await tester.pumpAndSettle();
      expect(find.text('سطوع مخصص'), findsOneWidget);
      final strip = tester.getRect(_tabStrip());
      final target = tester.getRect(filter);
      final visible = target.intersect(strip).width.clamp(0, target.width);
      debugPrint(
        'reader_tab_narrowing selected=filter width=${target.width.toStringAsFixed(2)} '
        'visible=${visible.toStringAsFixed(2)} tabX=${target.left.toStringAsFixed(2)}',
      );
      expect(visible, closeTo(target.width, .5));
      expect(filter.hitTestable(), findsOneWidget);
      expect(
        tester
            .getSemantics(filter)
            .getSemanticsData()
            .flagsCollection
            .isSelected,
        Tristate.isTrue,
      );
      expect(fixture.calls, 0);
    },
  );

  testWidgets(
    'R10K-053 control: browsing the RTL strip survives a settings rebuild without changing the selected tab',
    (tester) async {
      final fixture = _PanelFixture();
      await fixture.pump(tester, const Size(280, 640));
      final filter = _tab('filter');
      final position = Scrollable.of(
        tester.element(filter),
        axis: Axis.horizontal,
      ).position;
      await tester.ensureVisible(filter);
      await tester.pumpAndSettle();
      final browsed = position.pixels;
      expect(browsed, greaterThan(0));
      expect(filter.hitTestable(), findsOneWidget);
      expect(find.text('سطوع مخصص'), findsNothing);

      fixture.settings.value = fixture.settings.value.copyWith(
        cropBorders: true,
      );
      await tester.pumpAndSettle();
      expect(position.pixels, closeTo(browsed, .1));
      expect(filter.hitTestable(), findsOneWidget);
      expect(find.text('سطوع مخصص'), findsNothing);
      expect(fixture.calls, 0);
    },
  );
}
