import 'dart:ui' show Tristate;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_auto_scroll_button.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_page_indicator.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_settings_panel.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Finder keyed(String name) => find.byKey(ValueKey('manga-reader-$name'));

Future<void> _pump(
  WidgetTester tester,
  Widget content, {
  Size size = const Size(390, 844),
  double scale = 1,
  bool dark = true,
  double bottomInset = 0,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: dark
          ? AppTheme.createDarkTheme(null)
          : AppTheme.createLightTheme(null),
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            padding: EdgeInsets.only(bottom: bottomInset),
          ),
          child: Scaffold(
            body: Align(alignment: Alignment.bottomCenter, child: content),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Widget _panel({MangaReaderPanelTab tab = MangaReaderPanelTab.mode}) {
  var settings = const MangaReaderSettings(
    customBrightness: true,
    brightness: -40,
  );
  var mode = MangaReaderMode.pagedRtl;
  return StatefulBuilder(
    builder: (context, set) => MangaReaderSettingsPanel(
      settings: settings,
      mode: mode,
      doublePage: false,
      initialTab: tab,
      onMode: (m) => set(() => mode = m),
      onDoublePage: (_) {},
      onUpdate: (change) => set(() => settings = change(settings)),
      onOpenAllSettings: () {},
    ),
  );
}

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
  });

  testWidgets(
    'a11y C772: the immersive page badge keeps text contrast atop white artwork',
    (tester) async {
      await _pump(
        tester,
        const MangaReaderPageIndicator(
          visible: true,
          currentPage: 87,
          totalPages: 124,
        ),
      );
      final badge = find.byType(MangaReaderPageIndicator);
      final text = tester.widget<Text>(
        find.descendant(of: badge, matching: find.text('87/124')),
      );
      final backing = tester.widget<Container>(
        find.descendant(of: badge, matching: find.byType(Container)),
      );
      final color = (backing.decoration! as BoxDecoration).color!;
      final overArt = Color.alphaBlend(color, Colors.white);
      final ratio =
          (text.style!.color!.computeLuminance() + .05) /
          (overArt.computeLuminance() + .05);
      expect(ratio, greaterThanOrEqualTo(4.5));
    },
  );

  testWidgets(
    'page badge clears the home indicator while preserving number order',
    (tester) async {
      await _pump(
        tester,
        const MangaReaderPageIndicator(
          visible: true,
          currentPage: 2,
          totalPages: 14,
        ),
        bottomInset: 34,
      );
      final text = find.text('2/14');
      expect(Directionality.of(tester.element(text)), TextDirection.ltr);
      expect(tester.getBottomLeft(text).dy, lessThanOrEqualTo(844 - 34));
    },
  );

  testWidgets('auto-scroll exposes the exact action in each state', (
    tester,
  ) async {
    var calls = 0;
    for (final playing in [true, false]) {
      await _pump(
        tester,
        MangaReaderAutoScrollButton(
          isContinuousMode: true,
          isUiVisible: false,
          enabled: true,
          isPlaying: playing,
          onToggle: () => calls++,
        ),
      );
      final action = find.byTooltip(
        playing ? 'إيقاف التمرير التلقائي مؤقتًا' : 'تشغيل التمرير التلقائي',
      );
      expect(action, findsOneWidget);
      await tester.tap(action);
    }
    expect(calls, 2);
  });

  testWidgets('all three panel tabs fit in Arabic at 200 percent', (
    tester,
  ) async {
    await _pump(
      tester,
      _panel(),
      size: const Size(320, 640),
      scale: 2,
      dark: false,
    );
    for (final (tab, label) in [
      ('mode', 'وضع القراءة'),
      ('general', 'عام'),
      ('filter', 'فلتر مخصص'),
    ]) {
      final control = keyed('panel-tab-$tab');
      final title = find.descendant(of: control, matching: find.text(label));
      void expectWholeWords() {
        final paragraph = tester.renderObject<RenderParagraph>(title);
        expect(paragraph.didExceedMaxLines, isFalse, reason: label);
        for (final word in RegExp(r'\S+').allMatches(label)) {
          final boxes = paragraph.getBoxesForSelection(
            TextSelection(baseOffset: word.start, extentOffset: word.end),
          );
          expect(
            boxes.map((box) => box.top).toSet(),
            hasLength(1),
            reason:
                'Joined letters in ${word.group(0)} must stay on the same line',
          );
        }
      }

      expectWholeWords();
      expect(tester.getSize(control).height, greaterThanOrEqualTo(48));
      await tester.tap(control);
      await tester.pumpAndSettle();
      expectWholeWords();
    }
  });

  testWidgets(
    'at extreme type size the whole tab strip remains reachable in RTL',
    (tester) async {
      await _pump(tester, _panel(), size: const Size(280, 640), scale: 2.5);
      final tab = keyed('panel-tab-filter');
      final strip = find
          .ancestor(of: tab, matching: find.byType(SingleChildScrollView))
          .first;
      expect(
        tester.widget<SingleChildScrollView>(strip).scrollDirection,
        Axis.horizontal,
      );
      await tester.ensureVisible(tab);
      await tester.pumpAndSettle();
      await tester.tap(tab);
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(tab).getSemanticsData().flagsCollection.isSelected,
        Tristate.isTrue,
      );
      expect(find.text('سطوع مخصص'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the active underline repaints without rebuilding the tabs', (
    tester,
  ) async {
    await _pump(tester, _panel());
    final general = keyed('panel-tab-general');
    await tester.tap(general);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));

    final tabs = [keyed('panel-tab-mode'), general];
    final contents = <Element>{};
    final indicators = <RenderBox>[];
    for (final tab in tabs) {
      final column = find.descendant(of: tab, matching: find.byType(Column));
      final indicator = tester.renderObject<RenderFlex>(column).lastChild!;
      expect(indicator.size, const Size(64, 3));
      indicators.add(indicator);
      tester.element(column).visitChildren(contents.add);
    }
    final rebuilt = <Widget>[];
    final painted = <RenderObject>[];
    final previousBuild = debugOnRebuildDirtyWidget;
    final previousPaint = debugOnProfilePaint;
    try {
      debugOnRebuildDirtyWidget = (element, _) {
        if (contents.contains(element)) rebuilt.add(element.widget);
      };
      debugOnProfilePaint = painted.add;
      await tester.pump(const Duration(milliseconds: 54));
    } finally {
      debugOnRebuildDirtyWidget = previousBuild;
      debugOnProfilePaint = previousPaint;
    }
    expect(painted, containsAll(indicators));
    expect(rebuilt, isEmpty);
    await tester.pumpAndSettle();
    expect(
      tester
          .getSemantics(general)
          .getSemanticsData()
          .flagsCollection
          .isSelected,
      Tristate.isTrue,
    );
  });

  testWidgets('the tab splash no longer repaints the settings page', (
    tester,
  ) async {
    await _pump(tester, _panel());
    final general = keyed('panel-tab-general');
    await tester.tap(general);
    await tester.pump();
    // The underline has settled, but the Material ripple is still active.
    await tester.pump(const Duration(milliseconds: 180));

    final panel = find.byType(MangaReaderSettingsPanel);
    final body = find.descendant(
      of: panel,
      matching: find.byType(SingleChildScrollView),
    );
    final painted = <RenderObject>[];
    final previousPaint = debugOnProfilePaint;
    try {
      debugOnProfilePaint = painted.add;
      await tester.pump(const Duration(milliseconds: 16));
    } finally {
      debugOnProfilePaint = previousPaint;
    }
    expect(painted, contains(tester.renderObject(general)));
    expect(painted, isNot(contains(tester.renderObject(panel))));
    expect(painted, isNot(contains(tester.renderObject(body))));
    await tester.pumpAndSettle();
  });

  testWidgets('tab selection follows the visible settings page in semantics', (
    tester,
  ) async {
    await _pump(tester, _panel());
    for (final tab in ['general', 'filter', 'mode']) {
      final target = keyed('panel-tab-$tab');
      await tester.tap(target);
      await tester.pumpAndSettle();
      final data = tester.getSemantics(target).getSemanticsData();
      expect(data.role, SemanticsRole.tab);
      expect(data.flagsCollection.isSelected, Tristate.isTrue);
      for (final other in [
        'mode',
        'general',
        'filter',
      ].where((s) => s != tab)) {
        expect(
          tester
              .getSemantics(keyed('panel-tab-$other'))
              .getSemanticsData()
              .flagsCollection
              .isSelected,
          Tristate.isFalse,
        );
      }
    }
  });

  testWidgets(
    'brightness slider announces its actual setting and one-step adjustment',
    (tester) async {
      await _pump(tester, _panel(tab: MangaReaderPanelTab.filter));
      final data = tester.semantics
          .simulatedAccessibilityTraversal()
          .map((node) => node.getSemanticsData())
          .singleWhere((item) => item.flagsCollection.isSlider);
      expect(data.label, contains('السطوع'));
      expect(data.value, '-40');
      expect(data.increasedValue, '-39');
      expect(data.decreasedValue, '-41');
    },
  );

  testWidgets('mode chips show a non-color selection cue as selection moves', (
    tester,
  ) async {
    await _pump(tester, _panel());
    final mode = keyed('choice-mode-webtoon');
    await tester.tap(mode);
    await tester.pumpAndSettle();
    final selected = tester.widget<FilterChip>(mode);
    final previous = tester.widget<FilterChip>(keyed('choice-mode-pagedRtl'));
    expect(selected.selected, isTrue);
    expect(selected.showCheckmark, isNot(false));
    expect(
      selected.checkmarkColor,
      Theme.of(tester.element(mode)).colorScheme.onSurface,
    );
    expect(previous.selected, isFalse);
  });

  testWidgets('switching settings tabs remembers each list position', (
    tester,
  ) async {
    await _pump(tester, _panel(), size: const Size(320, 640));
    final scroll = find.descendant(
      of: find.byType(MangaReaderSettingsPanel),
      matching: find.byType(SingleChildScrollView),
    );
    final state = find.descendant(
      of: scroll,
      matching: find.byType(Scrollable),
    );
    double offset() => tester.state<ScrollableState>(state).position.pixels;
    await tester.drag(scroll, const Offset(0, -510));
    await tester.pumpAndSettle();
    final modeOffset = offset();
    expect(modeOffset, greaterThan(200));
    await tester.tap(keyed('panel-tab-general'));
    await tester.pumpAndSettle();
    expect(offset(), 0);
    await tester.tap(keyed('panel-tab-mode'));
    await tester.pumpAndSettle();
    expect(offset(), closeTo(modeOffset, 1));
  });

  testWidgets('reader settings section is discoverable by heading navigation', (
    tester,
  ) async {
    await _pump(tester, _panel());
    expect(
      tester
          .getSemantics(find.text('لهذه السلسلة'))
          .getSemanticsData()
          .flagsCollection
          .isHeader,
      isTrue,
    );
  });

  testWidgets(
    'selection of one tint channel leaves the other channels untouched',
    (tester) async {
      await _pump(
        tester,
        _panel(tab: MangaReaderPanelTab.filter),
        size: const Size(500, 1000),
      );
      await tester.tap(keyed('switch-color-filter'));
      await tester.pumpAndSettle();
      final green = keyed('slider-tint-g');
      final red = keyed('slider-tint-r');
      final blue = keyed('slider-tint-b');
      double val(Finder f) => tester.widget<Slider>(f).value;
      final before = (val(red), val(green), val(blue));
      await tester.ensureVisible(green);
      await tester.pumpAndSettle();
      await tester.tapAt(tester.getCenter(green));
      await tester.pumpAndSettle();
      expect(val(green), isNot(before.$2));
      expect((val(red), val(blue)), (before.$1, before.$3));
    },
  );
}
