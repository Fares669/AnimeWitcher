import 'dart:ui' show SemanticsAction, Tristate;

import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_settings_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsData;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _font = 'Readex Pro';
const _backgroundBlack = 'choice-background-black';
const _backgroundWhite = 'choice-background-white';
const _flashBlack = 'flash-color-0';
const _flashWhite = 'flash-color-1';

Finder _choice(String keyName) =>
    find.byKey(ValueKey<String>('manga-reader-$keyName'));

Future<SemanticsData> _choiceData(WidgetTester tester, String keyName) async {
  final chip = _choice(keyName);
  await tester.ensureVisible(chip);
  await tester.pumpAndSettle();
  return tester.getSemantics(chip).getSemanticsData();
}

class _PanelFixture {
  MangaReaderSettings settings = const MangaReaderSettings(
    flashOnPageChange: true,
  );
  int updates = 0;

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(fontFamily: _font),
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: MediaQuery.withClampedTextScaling(
            minScaleFactor: 2,
            maxScaleFactor: 2,
            child: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: StatefulBuilder(
                  builder: (context, setState) => MangaReaderSettingsPanel(
                    settings: settings,
                    mode: MangaReaderMode.pagedRtl,
                    doublePage: false,
                    onMode: (_) {},
                    onDoublePage: (_) {},
                    onUpdate: (change) => setState(() {
                      settings = change(settings);
                      updates++;
                    }),
                    onOpenAllSettings: () {},
                    initialTab: MangaReaderPanelTab.general,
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
    font.addFont(
      rootBundle.load('assets/fonts/readex_pro/ReadexPro-Regular.ttf'),
    );
    await font.load();
  });

  testWidgets(
    'R10K-046 screen readers distinguish the background and flash color choices',
    (tester) async {
      final fixture = _PanelFixture();
      await fixture.pump(tester);
      final choices = <SemanticsData>[
        await _choiceData(tester, _backgroundBlack),
        await _choiceData(tester, _backgroundWhite),
        await _choiceData(tester, _flashBlack),
        await _choiceData(tester, _flashWhite),
      ];
      final names = choices.map((data) => data.label).toList();
      debugPrint('reader_general_color_action_labels=$names');
      expect(names, [
        'لون الخلفية: أسود',
        'لون الخلفية: أبيض',
        'لون الوميض: أسود',
        'لون الوميض: أبيض',
      ]);
      for (final (i, data) in choices.indexed) {
        expect(data.hasAction(SemanticsAction.tap), isTrue);
        expect(
          data.flagsCollection.isSelected,
          i.isEven ? Tristate.isTrue : Tristate.isFalse,
        );
      }
      expect(fixture.updates, 0);
    },
  );

  testWidgets(
    'R10K-047 control: tapping each white chip changes only its own setting',
    (tester) async {
      final fixture = _PanelFixture();
      await fixture.pump(tester);

      Future<void> chooseWhite(String keyName) async {
        final chip = _choice(keyName);
        await tester.ensureVisible(chip);
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: chip, matching: find.text('أبيض')),
          findsOneWidget,
        );
        expect(chip.hitTestable(), findsOneWidget);
        await tester.tap(chip);
        await tester.pumpAndSettle();
        expect(tester.widget<FilterChip>(chip).selected, isTrue);
      }

      await chooseWhite(_backgroundWhite);
      expect(fixture.settings.background, MangaReaderBackground.white);
      expect(fixture.settings.flashColor, 0);
      expect(fixture.updates, 1);

      await chooseWhite(_flashWhite);
      expect(fixture.settings.background, MangaReaderBackground.white);
      expect(fixture.settings.flashColor, 1);
      expect(fixture.updates, 2);
    },
  );
}
