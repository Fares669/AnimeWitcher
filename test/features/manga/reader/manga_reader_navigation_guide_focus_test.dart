import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_auto_scroll_button.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_navigation_overlay.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _artifactOutput = String.fromEnvironment('READER_GUIDE_TEST_OUTPUT');
const _guideButton = 'إغلاق دليل مناطق اللمس';
const _scrollButton = 'تشغيل التمرير التلقائي';

class _Journey {
  final guideFocus = FocusNode(debugLabel: 'Fixture guide action');
  final readerFocus = FocusNode(debugLabel: 'Fixture reader shortcut ancestor');
  final boundary = GlobalKey();
  int closes = 0;
  int scrollToggles = 0;

  Future<void> start(
    WidgetTester tester, {
    required Size size,
    required double textScale,
    required int layout,
    required bool dark,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    addTearDown(guideFocus.dispose);
    addTearDown(readerFocus.dispose);
    var showGuide = true;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: dark
            ? AppTheme.createDarkTheme(null)
            : AppTheme.createLightTheme(null),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: RepaintBoundary(
            key: boundary,
            child: Focus(
              focusNode: readerFocus,
              child: StatefulBuilder(
                builder: (context, setState) => Stack(
                  fit: StackFit.expand,
                  children: [
                    const ColoredBox(color: Color(0xFFE6DED2)),
                    SafeArea(
                      child: MangaReaderAutoScrollButton(
                        isContinuousMode: true,
                        isUiVisible: false,
                        enabled: true,
                        isPlaying: false,
                        onToggle: () => scrollToggles++,
                      ),
                    ),
                    if (showGuide)
                      Positioned.fill(
                        child: MangaReaderNavigationOverlay(
                          navigationLayout: layout,
                          tappingInversion: 0,
                          isRtl: true,
                          focusNode: guideFocus,
                          onClose: () {
                            closes++;
                            setState(() => showGuide = false);
                            readerFocus.requestFocus();
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    guideFocus.requestFocus();
    await tester.pumpAndSettle();
  }

  Future<void> capture(WidgetTester tester, String name) async {
    if (_artifactOutput.isEmpty) return;
    final surface =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final bytes = await tester.runAsync(() async {
      final image = await surface.toImage(pixelRatio: 2);
      try {
        return (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
            .asUint8List();
      } finally {
        image.dispose();
      }
    });
    File('$_artifactOutput/$name.png').writeAsBytesSync(bytes!);
  }
}

Future<void> _tab(WidgetTester tester, {required bool backwards}) async {
  if (backwards) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.tab);
  if (backwards) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    final font = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await font.load();
  });

  for (final backwards in [false, true]) {
    testWidgets(
      'R10K-059 ${backwards ? 'reverse' : 'forward'} Tab keeps the Reader guide dismissible',
      (tester) async {
        final fixture = _Journey();
        final name = backwards ? 'reverse' : 'forward';
        await fixture.start(
          tester,
          size: backwards ? const Size(540, 440) : const Size(320, 560),
          textScale: backwards ? 1 : 2,
          layout: backwards ? 0 : 3,
          dark: !backwards,
        );
        expect(fixture.guideFocus.hasPrimaryFocus, isTrue);
        expect(find.bySemanticsLabel(_guideButton), findsOneWidget);
        await fixture.capture(tester, 'guide-initial-$name');

        await _tab(tester, backwards: backwards);
        final stayedOnGuide = fixture.guideFocus.hasPrimaryFocus;
        await fixture.capture(tester, 'guide-after-tab-$name');
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        debugPrint(
          'reader_guide_focus $name retained=$stayedOnGuide '
          'dismissals=${fixture.closes} behind=${fixture.scrollToggles}',
        );
        expect(
          (stayedOnGuide, fixture.closes, fixture.scrollToggles),
          (true, 1, 0),
        );
        expect(find.byType(MangaReaderNavigationOverlay), findsNothing);
        expect(fixture.readerFocus.hasPrimaryFocus, isTrue);

        // The actual background control remains reachable after dismissal.
        await _tab(tester, backwards: false);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(fixture.scrollToggles, 1);
        expect(fixture.closes, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('Reader guide focus control: touch still closes only the guide', (
    tester,
  ) async {
    final fixture = _Journey();
    await fixture.start(
      tester,
      size: const Size(320, 560),
      textScale: 2,
      layout: 3,
      dark: true,
    );
    final behindGuide = find.byTooltip(_scrollButton);
    expect(behindGuide.hitTestable(), findsNothing);
    await tester.tapAt(const Offset(8, 240));
    await tester.pumpAndSettle();
    expect((fixture.closes, fixture.scrollToggles), (1, 0));
    expect(behindGuide.hitTestable(), findsOneWidget);
    await tester.tap(behindGuide);
    expect((fixture.closes, fixture.scrollToggles), (1, 1));
    expect(tester.takeException(), isNull);
  });
}
