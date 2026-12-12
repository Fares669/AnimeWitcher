import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_settings_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _font = 'Readex Pro';
const _offNote = 'النقر يفتح أدوات القارئ أو يخفيها.';
final _toggle = find.byKey(
  const ValueKey<String>('manga-reader-switch-use-tap-zones'),
);
final _crop = find.byKey(const ValueKey<String>('manga-reader-switch-crop'));

Finder _layout(int id) =>
    find.byKey(ValueKey<String>('manga-reader-tap-zones-$id'));
Finder _inversion(int id) =>
    find.byKey(ValueKey<String>('manga-reader-invert-taps-$id'));

Finder _choices(String prefix) => find.byWidgetPredicate((widget) {
  final key = widget.key;
  return widget is FilterChip &&
      key is ValueKey<String> &&
      key.value.startsWith(prefix);
});
final _layouts = _choices('manga-reader-tap-zones-');
final _inversions = _choices('manga-reader-invert-taps-');

class _PanelFixture {
  _PanelFixture(this.settings, {this.touchDevice = true});

  MangaReaderSettings settings;
  final bool touchDevice;
  final changes = <MangaReaderSettings>[];

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 690);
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
                    onOpenAllSettings: () {},
                    touchDevice: touchDevice,
                    onUpdate: (change) => setState(() {
                      settings = change(settings);
                      changes.add(settings);
                    }),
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

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  expect(target.hitTestable(), findsOneWidget);
  await tester.tap(target);
  await tester.pumpAndSettle();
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
    'R10K-050 disabled page tap zones can be re-enabled in the Reader without losing their mappings',
    (tester) async {
      final fixture = _PanelFixture(
        const MangaReaderSettings(
          usePageTapZones: false,
          navigationLayout: 3,
          tappingInversion: 1,
        ),
      );
      await fixture.pump(tester);
      debugPrint(
        'reader_tap_zone_off toggle=${_toggle.evaluate().length} '
        'layout=${_layouts.evaluate().length} invert=${_inversions.evaluate().length}',
      );
      expect(_layouts, findsNothing);
      expect(_inversions, findsNothing);
      expect(_toggle, findsOneWidget);
      expect(find.text(_offNote), findsOneWidget);
      expect(tester.widget<CheckboxListTile>(_toggle).value, isFalse);
      expect(fixture.changes, isEmpty);

      await _tap(tester, _toggle);
      expect(fixture.settings.usePageTapZones, isTrue);
      expect(find.text(_offNote), findsNothing);
      expect(_layouts, findsNWidgets(6));
      expect(_inversions, findsNWidgets(4));
      expect(tester.widget<FilterChip>(_layout(3)).selected, isTrue);
      expect(tester.widget<FilterChip>(_inversion(1)).selected, isTrue);

      await _tap(tester, _layout(4));
      expect(fixture.settings.navigationLayout, 4);
      expect(fixture.settings.tappingInversion, 1);

      await _tap(tester, _toggle);
      expect(fixture.settings.usePageTapZones, isFalse);
      expect(_layouts, findsNothing);
      expect(_inversions, findsNothing);
      await _tap(tester, _toggle);
      expect(tester.widget<FilterChip>(_layout(4)).selected, isTrue);
      expect(tester.widget<FilterChip>(_inversion(1)).selected, isTrue);
      expect(
        fixture.changes.map(
          (s) => (s.usePageTapZones, s.navigationLayout, s.tappingInversion),
        ),
        [(true, 3, 1), (true, 4, 1), (false, 4, 1), (true, 4, 1)],
      );
    },
  );

  testWidgets(
    'R10K-051 control: the desktop Reader does not show touch-only options',
    (tester) async {
      final fixture = _PanelFixture(
        const MangaReaderSettings(navigationLayout: 3, tappingInversion: 1),
        touchDevice: false,
      );
      await fixture.pump(tester);
      expect(_toggle, findsNothing);
      expect(_layouts, findsNothing);
      expect(_inversions, findsNothing);
      expect(find.text(_offNote), findsNothing);
      await _tap(tester, _crop);
      expect(fixture.changes, hasLength(1));
      expect(fixture.settings.cropBorders, isTrue);
      expect(fixture.settings.usePageTapZones, isTrue);
      expect(fixture.settings.navigationLayout, 3);
      expect(fixture.settings.tappingInversion, 1);
    },
  );
}
