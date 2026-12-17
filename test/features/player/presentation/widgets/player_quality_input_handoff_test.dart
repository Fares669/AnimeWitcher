import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_settings_panel.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/arabic_surface_capture.dart';

const _surface = ValueKey<String>('offline-quality-input-handoff');
const _firstSource = 'Mirror Alpha';
const _secondSource = 'Mirror Beta';

void main() {
  setUpAll(loadArabicSurfaceFonts);

  for (final locale in ['ar', 'en']) {
    testWidgets(
      'P591 Escape after a touch-open Quality restores its row ($locale)',
      (tester) async {
        final panel = await _Panel.mount(tester, locale);
        await panel.openWithTouch();
        await panel.key(LogicalKeyboardKey.tab);
        expect(panel.inSettings, isTrue);
        await panel.key(LogicalKeyboardKey.escape);
        expect(find.text(_firstSource), findsNothing);
        expect(panel.dismissals, 0);
        expect(panel.choices, isEmpty);
        final returned = panel.focus(panel.quality).hasPrimaryFocus;
        await captureArabicSurface(tester, _surface, 'quality-escape-$locale');

        // The next Enter should act on Quality, not its enclosing Picture tab.
        await panel.key(LogicalKeyboardKey.enter);
        final reopened = find
            .text(_firstSource)
            .hitTestable()
            .evaluate()
            .length;
        debugPrint(
          'QUALITY591 escape $locale restored=$returned reopened=$reopened '
          'fetches=${panel.fetches}',
        );
        expect((returned, reopened, panel.fetches), (true, 1, 1));
        expect(panel.choices, isEmpty);
      },
    );
  }

  testWidgets(
    'P591 a keyboard source choice after touch-open returns to Quality',
    (tester) async {
      final panel = await _Panel.mount(tester, 'en');
      await panel.openWithTouch();
      final choiceFocus = panel.focus(_secondSource);
      for (var step = 0; step < 8 && !choiceFocus.hasPrimaryFocus; step++) {
        await panel.key(LogicalKeyboardKey.tab);
      }
      expect(choiceFocus.hasPrimaryFocus, isTrue);
      await panel.key(LogicalKeyboardKey.enter);

      expect(find.text(_firstSource), findsNothing);
      expect(panel.choices, [_secondSource]);
      final returned = panel.focus(panel.quality).hasPrimaryFocus;
      debugPrint(
        'QUALITY591 choice restored=$returned calls=${panel.choices.length}',
      );
      expect(returned, isTrue);
      expect(panel.fetches, 1);
      expect(panel.dismissals, 0);
    },
  );

  testWidgets('English Quality Back announces an English action', (
    tester,
  ) async {
    final panel = await _Panel.mount(tester, 'en');
    await panel.openWithTouch();
    final back = find.bySemanticsLabel('Back to player settings');
    expect(back, findsOneWidget);
    expect(find.bySemanticsLabel('رجوع إلى إعدادات المشغّل'), findsNothing);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.text(panel.quality), findsOneWidget);
    expect(find.text(_firstSource), findsNothing);
    expect(panel.dismissals, 0);
  });

  testWidgets(
    'P592 touch-only Quality Back still does not take keyboard focus',
    (tester) async {
      final panel = await _Panel.mount(tester, 'ar');
      await panel.openWithTouch();
      await tester.tap(find.bySemanticsLabel('رجوع إلى إعدادات المشغّل'));
      await tester.pumpAndSettle();

      expect(find.text(_firstSource), findsNothing);
      final returned = panel.focus(panel.quality).hasPrimaryFocus;
      debugPrint(
        'QUALITY592 touch restored=$returned fetches=${panel.fetches}',
      );
      expect(returned, isFalse);
      expect(panel.choices, isEmpty);
      expect(panel.dismissals, 0);
      expect(panel.fetches, 1);
    },
  );
}

class _Panel {
  _Panel(this.tester, this.language);

  final WidgetTester tester;
  final String language;
  final choices = <String>[];
  int fetches = 0;
  int dismissals = 0;

  bool get arabic => language == 'ar';
  String get quality => arabic ? 'الجودة' : 'Quality';
  String get picture => arabic ? 'الصورة' : 'Picture';

  static Future<_Panel> mount(WidgetTester tester, String language) async {
    final panel = _Panel(tester, language);
    tester.view
      ..physicalSize = panel.arabic
          ? const Size(390, 330)
          : const Size(840, 400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(language),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: panel.arabic
            ? AppTheme.createDarkTheme(null)
            : AppTheme.createLightTheme(null),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(panel.arabic ? 2 : 1)),
          child: child!,
        ),
        home: Scaffold(
          body: PlayerLtr(
            child: RepaintBoundary(
              key: _surface,
              child: ColoredBox(
                color: const Color(0xFF232632),
                child: Center(
                  child: PlayerSettingsPanel(
                    showAnime4k: false,
                    anime4kMode: Anime4kMode.off,
                    onAnime4kMode: (_) {},
                    showResize: true,
                    resizeIndex: 0,
                    resizeLabels: const ['Fit', 'Zoom'],
                    onResize: (_) {},
                    showSpeed: true,
                    speed: 1,
                    maxSpeed: 3,
                    onSpeed: (_) {},
                    qualityLabel: '1080p · Local preview',
                    qualityContext: 'offline-episode',
                    loadQualityChoices: () async {
                      panel.fetches++;
                      return [
                        for (final title in [_firstSource, _secondSource])
                          PlayerPanelChoice(
                            label: title,
                            selected: title == _firstSource,
                            onTap: () => panel.choices.add(title),
                          ),
                      ];
                    },
                    onDismiss: () => panel.dismissals++,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(panel.focus(panel.picture).hasPrimaryFocus, isTrue);
    return panel;
  }

  FocusNode focus(String label) => Focus.of(tester.element(find.text(label)));

  bool get inSettings =>
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<PlayerSettingsPanel>() !=
      null;

  Future<void> openWithTouch() async {
    await tester.tap(find.text(quality).hitTestable());
    await tester.pumpAndSettle();
    expect(find.text(_firstSource).hitTestable(), findsOneWidget);
    expect(fetches, 1);
  }

  Future<void> key(LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }
}
