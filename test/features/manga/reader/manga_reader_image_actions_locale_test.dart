import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_image_actions_sheet.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _capture = ValueKey('reader-image-actions-viewport');
const _open = ValueKey('open-reader-page-menu');
const _sceneOutput = String.fromEnvironment('READER_IMAGE_ACTIONS_TEST_OUTPUT');
const _enLabels = ['Set as cover', 'Share', 'Save'];
const _arLabels = ['تعيين كغلاف', 'مشاركة', 'حفظ'];

Future<void> _captureFixture(WidgetTester t, String scene) async {
  if (_sceneOutput.isEmpty) return;
  await t.runAsync(() async {
    final boundary = t.renderObject<RenderRepaintBoundary>(
      find.byKey(_capture),
    );
    final image = await boundary.toImage();
    try {
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File('$_sceneOutput/$scene.png').writeAsBytes(
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  });
}

Future<void> _openSheet(
  WidgetTester t,
  List<String?> choices, {
  required Locale locale,
  required Size size,
  required double scale,
  bool installAppDelegate = true,
  bool light = false,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: locale,
      localizationsDelegates: installAppDelegate
          ? AppLocalizations.localizationsDelegates
          : null,
      supportedLocales: installAppDelegate
          ? AppLocalizations.supportedLocales
          : const [Locale('en')],
      theme: light
          ? AppTheme.createLightTheme(null)
          : AppTheme.createDarkTheme(null),
      builder: (context, navigator) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: RepaintBoundary(key: _capture, child: navigator),
      ),
      home: Scaffold(
        body: Center(
          child: Builder(
            builder: (context) => FilledButton(
              key: _open,
              onPressed: () async {
                final action = await showModalBottomSheet<String>(
                  context: context,
                  showDragHandle: true,
                  builder: (sheetContext) => MangaReaderImageActionsSheet(
                    onSetCover: () => Navigator.of(sheetContext).pop('cover'),
                    onShare: () => Navigator.of(sheetContext).pop('share'),
                    onSave: () => Navigator.of(sheetContext).pop('save'),
                  ),
                );
                choices.add(action);
              },
              child: const Icon(Icons.more_horiz),
            ),
          ),
        ),
      ),
    ),
  );
  await _showSheet(t);
}

Future<void> _showSheet(WidgetTester t) async {
  await t.tap(find.byKey(_open));
  await t.pumpAndSettle();
}

List<String> _labels(WidgetTester t) => t
    .widgetList<Text>(
      find.descendant(
        of: find.byType(MangaReaderImageActionsSheet),
        matching: find.byType(Text),
      ),
    )
    .map((widget) => widget.data!)
    .toList();

void _expectMenu(
  WidgetTester t, {
  required List<String> labels,
  required TextDirection direction,
  required bool stacked,
}) {
  final sheet = find.byType(MangaReaderImageActionsSheet);
  expect(t.takeException(), isNull);
  expect(Directionality.of(t.element(sheet)), direction);
  expect(_labels(t), labels);
  final clickable = t.semantics
      .simulatedAccessibilityTraversal()
      .map((node) => node.getSemanticsData())
      .where(
        (data) =>
            labels.contains(data.label) && data.hasAction(SemanticsAction.tap),
      )
      .map((data) => data.label);
  expect(clickable, unorderedEquals(labels));
  final positions = <Offset>[];
  final bounds = t.getRect(sheet);
  for (final label in labels) {
    final button = find.widgetWithText(TextButton, label);
    expect(button.hitTestable(), findsOneWidget);
    final rect = t.getRect(button);
    expect(rect.width, greaterThanOrEqualTo(48));
    expect(rect.height, greaterThanOrEqualTo(48));
    expect(bounds.contains(rect.center), isTrue);
    final text = t.renderObject<RenderParagraph>(find.text(label));
    expect(text.didExceedMaxLines, isFalse);
    positions.add(rect.center);
  }
  debugPrint(
    'reader_image_action_menu direction=$direction stacked=$stacked centers=$positions',
  );
  if (stacked) {
    expect(positions[0].dy, lessThan(positions[1].dy));
    expect(positions[1].dy, lessThan(positions[2].dy));
  } else {
    expect(positions[0].dy, closeTo(positions[2].dy, 0.5));
    expect(positions[0].dx, lessThan(positions[1].dx));
    expect(positions[1].dx, lessThan(positions[2].dx));
  }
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
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  testWidgets(
    'R10K-058 English compact image action sheet exposes its three localized buttons',
    (t) async {
      final choices = <String?>[];
      await _openSheet(
        t,
        choices,
        locale: const Locale('en'),
        size: const Size(320, 460),
        scale: 2,
      );
      debugPrint('image_actions_en_compact labels=${_labels(t)}');
      await _captureFixture(t, 'en-compact');
      _expectMenu(
        t,
        labels: _enLabels,
        direction: TextDirection.ltr,
        stacked: true,
      );
      await t.tap(find.text('Save').hitTestable());
      await t.pumpAndSettle();
      expect(choices, ['save']);
      expect(find.byType(MangaReaderImageActionsSheet), findsNothing);
    },
  );

  testWidgets(
    'R10K-058 English wide image action sheet keeps native keyboard selection',
    (t) async {
      final choices = <String?>[];
      await _openSheet(
        t,
        choices,
        locale: const Locale('en'),
        size: const Size(840, 560),
        scale: 1,
        light: true,
      );
      debugPrint('image_actions_en_wide labels=${_labels(t)}');
      await _captureFixture(t, 'en-wide');
      _expectMenu(
        t,
        labels: _enLabels,
        direction: TextDirection.ltr,
        stacked: false,
      );
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(choices, ['share']);
      await _showSheet(t);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(choices, ['share', null]);
      expect(find.byKey(_open).hitTestable(), findsOneWidget);
    },
  );

  testWidgets('Image action sheet preserves Arabic at increased text scale', (
    t,
  ) async {
    final choices = <String?>[];
    await _openSheet(
      t,
      choices,
      locale: const Locale('ar'),
      size: const Size(320, 460),
      scale: 2,
    );
    await _captureFixture(t, 'ar-compact');
    _expectMenu(
      t,
      labels: _arLabels,
      direction: TextDirection.rtl,
      stacked: true,
    );
    await t.tap(find.text('تعيين كغلاف').hitTestable());
    await t.pumpAndSettle();
    expect(choices, ['cover']);
  });

  testWidgets('Image action sheet keeps Arabic without the app delegate', (
    t,
  ) async {
    final choices = <String?>[];
    await _openSheet(
      t,
      choices,
      locale: const Locale('en'),
      size: const Size(320, 460),
      scale: 2,
      installAppDelegate: false,
    );
    expect(_labels(t), _arLabels);
    await t.tap(find.text('مشاركة').hitTestable());
    await t.pumpAndSettle();
    expect(choices, ['share']);
  });
}
