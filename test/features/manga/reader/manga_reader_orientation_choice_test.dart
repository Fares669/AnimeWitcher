import 'dart:ui' show Tristate;

import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_settings_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsData;
import 'package:flutter_test/flutter_test.dart';

const _mangaId = 'inert-orientation-fixture';
const _open = ValueKey('open local Reader settings');
const _sharedOrientation = MangaReaderOrientation.lockedLandscape;
const _explicitOrientation = MangaReaderOrientation.lockedPortrait;
const _sharedCaption = 'الافتراضي: عرضي مقفل';
final _defaultChip = _orientationChip('default');
final _overrideChip = _orientationChip('lockedPortrait');

Finder _orientationChip(String id) =>
    find.byKey(ValueKey('manga-reader-orientation-$id'));

class _OrientationMenu {
  _OrientationMenu({MangaReaderOrientation? override})
    : settings = MangaReaderSettings(
        defaultOrientation: _sharedOrientation,
        personalOrientation: {if (override != null) _mangaId: override},
      );

  MangaReaderSettings settings;
  final choices = <MangaReaderOrientation?>[];

  Future<void> start(WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                key: _open,
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (context) => Directionality(
                    textDirection: TextDirection.rtl,
                    child: MediaQuery.withClampedTextScaling(
                      minScaleFactor: 2,
                      maxScaleFactor: 2,
                      child: StatefulBuilder(
                        builder: (context, update) => MangaReaderSettingsPanel(
                          settings: settings,
                          mode: MangaReaderMode.pagedRtl,
                          doublePage: false,
                          orientation: settings.hasOwnOrientation(_mangaId)
                              ? settings.orientationForManga(_mangaId)
                              : null,
                          onMode: (_) {},
                          onDoublePage: (_) {},
                          onUpdate: (_) {},
                          onOpenAllSettings: () {},
                          onOrientation: (value) => update(() {
                            choices.add(value);
                            settings = value == null
                                ? settings.withoutMangaOrientation(_mangaId)
                                : settings.withMangaOrientation(
                                    _mangaId,
                                    value,
                                  );
                          }),
                        ),
                      ),
                    ),
                  ),
                ),
                child: const Text('إعدادات القارئ'),
              ),
            ),
          ),
        ),
      ),
    );
    await reopen(tester);
  }

  Future<void> reopen(WidgetTester tester) async {
    await tester.tap(find.byKey(_open));
    await tester.pumpAndSettle();
  }
}

Future<SemanticsData> _choiceData(WidgetTester tester, Finder choice) async {
  await tester.ensureVisible(choice);
  await tester.pumpAndSettle();
  return tester.getSemantics(choice).getSemanticsData();
}

void main() {
  testWidgets(
    'R10K-042 the selected inherited rotation tells the user the actual direction',
    (tester) async {
      final menu = _OrientationMenu();
      await menu.start(tester);
      final semantics = await _choiceData(tester, _defaultChip);
      final chip = tester.widget<FilterChip>(_defaultChip);
      final painted = (chip.label as Text).data;
      debugPrint(
        'reader_inherited_orientation painted=$painted spoken=${semantics.label} '
        'selected=${semantics.flagsCollection.isSelected} actual=${menu.settings.orientationForManga(_mangaId)}',
      );
      expect(chip.selected, isTrue);
      expect(semantics.flagsCollection.isSelected, Tristate.isTrue);
      expect(menu.settings.orientationForManga(_mangaId), _sharedOrientation);
      expect(menu.choices, isEmpty);
      expect(painted, _sharedCaption);
      expect(semantics.label, _sharedCaption);
    },
  );

  testWidgets(
    'R10K-043 control: Back preserves a named override without writes, while an explicit reset still inherits',
    (tester) async {
      final menu = _OrientationMenu(override: _explicitOrientation);
      await menu.start(tester);
      final initial = await _choiceData(tester, _overrideChip);
      expect(initial.label, 'طولي مقفل');
      expect(initial.flagsCollection.isSelected, Tristate.isTrue);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(MangaReaderSettingsPanel), findsNothing);
      expect(menu.choices, isEmpty);
      expect(menu.settings.orientationForManga(_mangaId), _explicitOrientation);

      await menu.reopen(tester);
      final restored = await _choiceData(tester, _overrideChip);
      expect(restored.flagsCollection.isSelected, Tristate.isTrue);
      expect(menu.choices, isEmpty);
      await _choiceData(tester, _defaultChip);
      await tester.tap(_defaultChip);
      await tester.pumpAndSettle();
      expect(menu.choices, [null]);
      expect(menu.settings.hasOwnOrientation(_mangaId), isFalse);
      expect(menu.settings.orientationForManga(_mangaId), _sharedOrientation);
    },
  );
}
