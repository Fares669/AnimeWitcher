import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_settings_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _leftToRight = MangaReaderMode.horizontalContinuous;
const _rightToLeft = MangaReaderMode.horizontalContinuousRtl;
const _background = MangaReaderMode.webtoon;
const _modeKey = 'manga-reader-vertical-bar-';
const _original = [
  MangaReaderMode.pagedLtr,
  MangaReaderMode.pagedRtl,
  MangaReaderMode.vertical,
  MangaReaderMode.webtoon,
  MangaReaderMode.verticalContinuous,
];

Finder _chip(MangaReaderMode mode) =>
    find.byKey(ValueKey<String>('$_modeKey${mode.name}'));

final _chips = find.byWidgetPredicate((widget) {
  final key = widget.key;
  return widget is FilterChip &&
      key is ValueKey<String> &&
      key.value.startsWith(_modeKey);
});

List<String> _optionIds(WidgetTester tester) => [
  for (final widget in tester.widgetList<FilterChip>(_chips))
    (widget.key! as ValueKey<String>).value.substring(_modeKey.length),
];

class _PanelFixture {
  _PanelFixture(this.settings, {this.scale = 1.0});

  MangaReaderSettings settings;
  final double scale;
  int updates = 0;
  int modeChanges = 0;

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: StatefulBuilder(
                    builder: (context, update) => MangaReaderSettingsPanel(
                      settings: settings,
                      mode: _leftToRight,
                      doublePage: false,
                      initialTab: MangaReaderPanelTab.general,
                      onMode: (_) => modeChanges++,
                      onDoublePage: (_) {},
                      onOpenAllSettings: () {},
                      onUpdate: (change) => update(() {
                        settings = change(settings);
                        updates++;
                      }),
                    ),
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

Future<void> _tapChip(WidgetTester tester, MangaReaderMode mode) async {
  final target = _chip(mode);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  expect(target.hitTestable(), findsOneWidget);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'R10K-030 both horizontal continuous directions independently accept or clear a side toolbar',
    (tester) async {
      final fixture = _PanelFixture(
        const MangaReaderSettings(
          verticalBarModes: {_rightToLeft, _background},
        ),
        scale: 2,
      );
      await fixture.pump(tester);
      final ids = _optionIds(tester);
      debugPrint('reader_side_toolbar_modes count=${ids.length} choices=$ids');
      expect(ids, [
        ..._original.map((mode) => mode.name),
        _leftToRight.name,
        _rightToLeft.name,
      ]);
      expect(tester.widget<FilterChip>(_chip(_leftToRight)).selected, isFalse);
      expect(tester.widget<FilterChip>(_chip(_rightToLeft)).selected, isTrue);

      await _tapChip(tester, _leftToRight);
      expect(fixture.settings.verticalBarModes, {
        _leftToRight,
        _rightToLeft,
        _background,
      });
      await _tapChip(tester, _rightToLeft);
      expect(fixture.settings.verticalBarModes, {_leftToRight, _background});
      expect(tester.widget<FilterChip>(_chip(_rightToLeft)).selected, isFalse);
      expect(tester.widget<FilterChip>(_chip(_leftToRight)).selected, isTrue);
      expect(fixture.updates, 2);
      expect(fixture.modeChanges, 0);
    },
  );

  testWidgets(
    'R10K-031 control: the five earlier side toolbar choices keep their order and state',
    (tester) async {
      final fixture = _PanelFixture(
        const MangaReaderSettings(
          verticalBarModes: {MangaReaderMode.pagedRtl, MangaReaderMode.webtoon},
        ),
      );
      await fixture.pump(tester);
      expect(
        _optionIds(tester).take(_original.length),
        _original.map((v) => v.name),
      );
      final selected = <MangaReaderMode>[
        for (final mode in _original)
          if (tester.widget<FilterChip>(_chip(mode)).selected) mode,
      ];
      expect(selected, [MangaReaderMode.pagedRtl, MangaReaderMode.webtoon]);
      expect(fixture.updates, 0);
      expect(fixture.modeChanges, 0);
    },
  );
}
