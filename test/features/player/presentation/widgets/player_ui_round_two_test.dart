import 'dart:io';

import 'package:animewitcher/features/player/data/adaptive_line_source.dart';
import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/presentation/widgets/anime4k_player_sheet.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_control_components.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_side_panel.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/player_ui_fonts.dart';

const _frame = Key('player-dialog-frame');
const _open = Key('open-sheet');
const _font = 'Readex Pro';
const _title = '«رحلة Akira 2»';

Future<void> _pump(
  WidgetTester tester,
  Widget content, {
  Size size = const Size(680, 320),
  double scale = 2,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await loadPlayerUiFonts(tester);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData.dark().copyWith(
        textTheme: ThemeData.dark().textTheme.apply(fontFamily: _font),
      ),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: RepaintBoundary(key: _frame, child: child!),
      ),
      home: Scaffold(body: PlayerLtr(child: content)),
    ),
  );
  await tester.pumpAndSettle();
}

Future<(List<Anime4kMode>, List<AdaptiveLines>)> _sheet(
  WidgetTester tester, {
  Size size = const Size(680, 320),
  double scale = 2,
  Anime4kMode active = Anime4kMode.a,
}) async {
  final modes = <Anime4kMode>[], lines = <AdaptiveLines>[];
  await _pump(
    tester,
    Builder(
      builder: (context) => Center(
        child: TextButton(
          key: _open,
          onPressed: () => Anime4kPlayerSheet.show(
            context: context,
            currentMode: active,
            lineStrength: AdaptiveLines.light,
            onModeSelected: modes.add,
            onLineStrengthSelected: lines.add,
          ),
          child: const Text('إعدادات الصورة'),
        ),
      ),
    ),
    size: size,
    scale: scale,
  );
  await tester.tap(find.byKey(_open));
  await tester.pumpAndSettle();
  return (modes, lines);
}

void main() {
  testWidgets(
    '169 Arabic titles keep natural punctuation without moving transport controls',
    (t) async {
      Future<void> check(
        String title,
        String label,
        TextDirection titleDir,
        TextDirection labelDir,
      ) async {
        await _pump(
          t,
          PlayerTopBar(
            title: title,
            episodeLabel: label,
            trailing: const Icon(Icons.settings),
          ),
          scale: 1.4,
        );
        final a = find.text(title), b = find.text(label);
        final wa = t.widget<Text>(a), wb = t.widget<Text>(b);
        TextDirection dir(Text w, Finder f) =>
            w.textDirection ?? Directionality.of(t.element(f));
        debugPrint('ROUND169 title=${dir(wa, a)} episode=${dir(wb, b)}');
        expect(dir(wa, a), titleDir);
        expect(dir(wb, b), labelDir);
        expect(
          t.getCenter(find.byIcon(Icons.settings)).dx,
          greaterThan(t.getCenter(a).dx),
        );
      }

      await check(
        _title,
        'Episode 12 (Final)',
        TextDirection.rtl,
        TextDirection.ltr,
      );
      await check(
        'Akira (1988)',
        'الحلقة ١٢ (الأخيرة)',
        TextDirection.ltr,
        TextDirection.rtl,
      );
    },
  );

  testWidgets(
    '172 long current-mode explanation scrolls with the choices at 3x',
    (t) async {
      final (modes, lines) = await _sheet(
        t,
        size: const Size(540, 230),
        scale: 3,
        active: Anime4kMode.aa,
      );
      expect(t.takeException(), isNull);
      final list = find.byType(SingleChildScrollView);
      final viewport = t.getSize(list).height;
      debugPrint('ROUND172 scrollHeight=$viewport');
      expect(viewport, greaterThanOrEqualTo(48));
      await t.ensureVisible(find.text('قوي جدًا'));
      await t.pumpAndSettle();
      await t.tap(find.text('قوي جدًا').hitTestable());
      await t.pumpAndSettle();
      expect(lines, [AdaptiveLines.values.last]);
      expect(modes, isEmpty);
    },
  );

  testWidgets(
    '173 named close dismisses Anime4K without changing either setting',
    (t) async {
      final (modes, lines) = await _sheet(t, active: Anime4kMode.bb);
      final close = MaterialLocalizations.of(t.element(find.text('ANIME4K')))
          .closeButtonTooltip;
      expect(find.byTooltip(close), findsOneWidget);
      expect(
        t.getSize(find.byTooltip(close)).shortestSide,
        greaterThanOrEqualTo(48),
      );
      await t.tap(find.byTooltip(close));
      await t.pumpAndSettle();
      expect(find.byKey(_open).hitTestable(), findsOneWidget);
      expect(find.text('ANIME4K'), findsNothing);
      expect((modes.length, lines.length), (0, 0));
    },
  );

  testWidgets(
    '174 Escape cancels the real dialog and a later explicit choice commits once',
    (t) async {
      final (modes, lines) = await _sheet(t);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.text('ANIME4K'), findsNothing);
      expect((modes.length, lines.length), (0, 0));
      await t.tap(find.byKey(_open));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('النمط B'));
      await t.tap(find.text('النمط B'));
      await t.pumpAndSettle();
      expect(modes, [Anime4kMode.b]);
      expect(lines, isEmpty);
    },
  );

  testWidgets(
    '175 a 240px split window still shows a usable panel and dismiss region',
    (t) async {
      var dismisses = 0;
      await _pump(
        t,
        PlayerSidePanel(
          isVisible: true,
          onDismiss: () => dismisses++,
          child: const Center(child: Text('لوحة')),
        ),
        size: const Size(240, 320),
        scale: 1.6,
      );
      expect(t.takeException(), isNull);
      final width = t.getSize(find.byType(OverflowBox)).width;
      debugPrint('ROUND175 drawer=$width');
      expect(width, inInclusiveRange(190, 228));
      await t.tapAt(const Offset(3, 150));
      expect(dismisses, 1);
    },
  );

  testWidgets(
    '176 open drawer scrim has a localized dismissal action, removed while closing',
    (t) async {
      var open = true, closes = 0;
      await _pump(
        t,
        StatefulBuilder(
          builder: (context, set) => PlayerSidePanel(
            isVisible: open,
            onDismiss: () {
              closes++;
              set(() => open = false);
            },
            child: const Text('قائمة الحلقات'),
          ),
        ),
      );
      final dismiss = MaterialLocalizations.of(
        t.element(find.text('قائمة الحلقات')),
      ).modalBarrierDismissLabel;
      // Check the exposed accessibility tree, not the widget's cached
      // debugSemantics after ExcludeSemantics hides the animated panel.
      final scrim = find.semantics.byLabel(dismiss);
      expect(scrim, findsOne);
      t.semantics.tap(scrim);
      await t.pump();
      expect(closes, 1);
      expect(scrim, findsNothing);
      await t.pumpAndSettle();
    },
  );

  testWidgets(
    'Arabic large-type Anime4K dialog golden',
    (t) => capturePlayerDialogGolden(t, 'anime4k_ar_175.png'),
    skip: !Platform.isLinux,
  );
}

Future<void> capturePlayerDialogGolden(WidgetTester t, String name) async {
  await _sheet(
    t,
    size: const Size(700, 360),
    scale: 1.75,
    active: Anime4kMode.bb,
  );
  expect(t.takeException(), isNull);
  await expectLater(find.byKey(_frame), matchesGoldenFile('goldens/$name'));
}
