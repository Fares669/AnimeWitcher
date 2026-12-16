import 'dart:ui' as ui;

import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/onboarding/first_run_setup_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/live_previews.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

Future<void> _open(WidgetTester t, Size size, {double scale = 1}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: AppTheme.createDarkTheme(null),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showFirstRunSetup(context),
                child: const Text('بدء'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('بدء'));
  await t.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = FontLoader(AppTheme.appFontFamily);
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$w.ttf'));
    }
    await font.load();
  });

  testWidgets('wordmark and progress fit the narrow first-run header at 200%', (
    t,
  ) async {
    await _open(t, const Size(320, 680), scale: 2);
    expect(find.text('الخطوة 1 من 3'), findsOneWidget);
    expect(find.text('التالي').hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'Next from a scrolled preview opens the new step at its heading',
    (t) async {
      await _open(t, const Size(390, 720));
      final scroller = find
          .descendant(
            of: find.byType(FirstRunSetupScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      await t.drag(scroller, const Offset(0, -550));
      await t.pumpAndSettle();
      expect(
        t.state<ScrollableState>(scroller).position.pixels,
        greaterThan(200),
      );
      await t.tap(find.text('التالي'));
      await t.pumpAndSettle();
      expect(t.state<ScrollableState>(scroller).position.pixels, 0);
      expect(find.text('المشغل').hitTestable(), findsOneWidget);
      await t.tap(find.text('رجوع'));
      await t.pumpAndSettle();
      expect(find.text('المظهر').hitTestable(), findsOneWidget);
    },
  );

  testWidgets('layout choices announce the selected option and still toggle', (
    t,
  ) async {
    await _open(t, const Size(1280, 950));
    final side = find.text('شريط جانبي').first;
    await t.ensureVisible(side);
    await t.tap(side);
    await t.pumpAndSettle();
    final selected = t.getSemantics(side).getSemanticsData();
    expect(selected.hasAction(ui.SemanticsAction.tap), isTrue);
    expect(selected.flagsCollection.isSelected, ui.Tristate.isTrue);
    final old = t
        .getSemantics(find.text('الشريط السفلي').first)
        .getSemanticsData();
    expect(old.flagsCollection.isSelected, ui.Tristate.isFalse);
  });

  testWidgets('the current step title is a navigable accessibility heading', (
    t,
  ) async {
    await _open(t, const Size(390, 720));
    final title = t.getSemantics(find.text('المظهر')).getSemanticsData();
    expect(title.flagsCollection.isHeader, isTrue);
    await t.tap(find.text('التالي'));
    await t.pumpAndSettle();
    expect(
      t
          .getSemantics(find.text('المشغل'))
          .getSemanticsData()
          .flagsCollection
          .isHeader,
      isTrue,
    );
  });

  testWidgets(
    'a visual player example does not advertise an inert Skip control',
    (t) async {
      await _open(t, const Size(1280, 950));
      await t.tap(find.text('التالي'));
      await t.pumpAndSettle();
      expect(find.text('المشغل'), findsOneWidget);
      final preview = find.byType(LivePreviewFrame);
      final skipText = find.descendant(
        of: preview,
        matching: find.text('تخطي المقدمة'),
      );
      expect(skipText, findsOneWidget);
      // The sample button is painted but is not a second, nonfunctional control.
      expect(
        t
            .getSemantics(skipText)
            .getSemanticsData()
            .hasAction(ui.SemanticsAction.tap),
        isFalse,
      );
      expect(find.text('تخطي المقدمة والخاتمة').hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'the preview explanation grows at large text rather than clipping',
    (t) async {
      await _open(t, const Size(840, 950), scale: 2);
      await t.tap(find.text('التالي'));
      await t.pumpAndSettle();
      expect(find.text('المشغل'), findsOneWidget);
      final auto = find.text('تخطي المقدمة تلقائيًا');
      await t.ensureVisible(auto);
      await t.tap(auto);
      await t.pumpAndSettle();
      final note = find.text('تبدأ الحلقة بعد المقدمة دون إظهار زر التخطي.');
      expect(note, findsOneWidget);
      final p = t.renderObject<RenderParagraph>(note);
      final boxes = p.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: p.text.toPlainText().length),
      );
      expect(boxes, isNotEmpty);
      expect(boxes.last.bottom, lessThanOrEqualTo(p.size.height + 1));
      expect(t.takeException(), isNull);
    },
  );
}
