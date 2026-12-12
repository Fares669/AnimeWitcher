import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_settings_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _font = 'Readex Pro';
const _brightnessLabel = 'السطوع';
const _opacityLabel = 'عتامة الفلتر';
const _oldOpacityLabel = 'الشفافية';
const _color = 0x80d4a529;

final _alpha = find.byKey(const ValueKey('manga-reader-slider-tint-strength'));
final _brightness = find.byKey(
  const ValueKey('manga-reader-slider-brightness'),
);

Future<SemanticsData> _readSlider(
  WidgetTester tester,
  Finder slider,
  List<String> labels,
) async {
  await tester.ensureVisible(slider);
  await tester.pumpAndSettle();
  return tester.semantics
      .simulatedAccessibilityTraversal()
      .map((node) => node.getSemanticsData())
      .singleWhere(
        (data) => data.flagsCollection.isSlider && labels.contains(data.label),
      );
}

class _FilterPanel {
  var settings = const MangaReaderSettings(
    customBrightness: true,
    brightness: -75,
    colorFilter: true,
    colorFilterValue: _color,
  );
  int updates = 0;

  Future<void> pump(
    WidgetTester t, {
    Size size = const Size(390, 844),
    double scale = 1,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData(fontFamily: _font),
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: Align(
                  alignment: Alignment.bottomCenter,
                  child: StatefulBuilder(
                    builder: (context, update) => MangaReaderSettingsPanel(
                      settings: settings,
                      mode: MangaReaderMode.webtoon,
                      doublePage: false,
                      initialTab: MangaReaderPanelTab.filter,
                      onMode: (_) {},
                      onDoublePage: (_) {},
                      onUpdate: (change) => update(() {
                        settings = change(settings);
                        updates++;
                      }),
                      onOpenAllSettings: () {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }
}

void main() {
  setUpAll(() async {
    final font = FontLoader(_font);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await font.load();
  });

  testWidgets(
    'R10K-020 tint strength shows and announces exact opacity percentages',
    (t) async {
      final panel = _FilterPanel();
      await panel.pump(t);
      final data = await _readSlider(t, _alpha, [
        _opacityLabel,
        _oldOpacityLabel,
      ]);
      debugPrint(
        'reader_tint_opacity label=${data.label} value=${data.value} previous=${data.decreasedValue} next=${data.increasedValue}',
      );
      expect(data.label, _opacityLabel);
      expect(data.value, '50.2%');
      expect(data.decreasedValue, '49.8%');
      expect(data.increasedValue, '50.6%');
      expect(find.text('50.2%'), findsOneWidget);
      expect(panel.updates, 0);
    },
  );

  testWidgets(
    'R10K-021 narrow filter panel does not break the Arabic brightness word',
    (t) async {
      await _FilterPanel().pump(t, size: const Size(208, 840), scale: 3.2);
      final slider = await _readSlider(t, _brightness, [_brightnessLabel]);
      final label = find.text(_brightnessLabel);
      final rich = find.descendant(of: label, matching: find.byType(RichText));
      final paragraph = t.renderObject<RenderParagraph>(rich);
      final boxes = paragraph.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: 6),
      );
      final lineCount = boxes.map((box) => box.top).toSet().length;
      final painted = t.getRect(rich);
      final scale =
          (paragraph.localToGlobal(const Offset(0, 100)) -
                  paragraph.localToGlobal(Offset.zero))
              .distance /
          100;
      final size = 15 * 3.2 * scale;
      debugPrint(
        'reader_brightness_word lines=$lineCount '
        'width=${painted.width.toStringAsFixed(2)}dp '
        'font=${size.toStringAsFixed(2)}dp',
      );
      expect(lineCount, 1);
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(painted.width, lessThanOrEqualTo(168.01));
      expect(size, greaterThanOrEqualTo(36));
      expect(slider.value, '-75');
      expect(slider.increasedValue, '-74');
    },
  );

  testWidgets(
    'R10K-022 control: one opacity adjustment changes alpha once without changing RGB',
    (t) async {
      final panel = _FilterPanel();
      await panel.pump(t);
      await t.ensureVisible(_alpha);
      final control = t.widget<FocusableActionDetector>(
        find.descendant(
          of: _alpha,
          matching: find.byType(FocusableActionDetector),
        ),
      );
      control.focusNode!.requestFocus();
      await t.pumpAndSettle();
      expect(control.focusNode!.hasPrimaryFocus, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pumpAndSettle();
      expect(panel.updates, 1);
      expect(panel.settings.colorFilterValue >> 24, 129);
      expect(panel.settings.colorFilterValue & 0x00ffffff, _color & 0x00ffffff);
    },
  );

  testWidgets(
    'R10K-023 control: regular-width brightness labels and values stay inline',
    (t) async {
      final panel = _FilterPanel();
      await panel.pump(t, size: const Size(540, 940));
      await _readSlider(t, _brightness, [_brightnessLabel]);
      final name = t.getCenter(find.text(_brightnessLabel));
      final value = t.getCenter(find.text('-75'));
      expect(name.dy, closeTo(value.dy, .1));
      expect(name.dx, greaterThan(value.dx));
      expect(panel.updates, 0);
    },
  );
}
