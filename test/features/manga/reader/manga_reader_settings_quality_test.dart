import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings_provider.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Settings extends MangaReaderSettingsNotifier {
  @override
  MangaReaderSettings build() => const MangaReaderSettings(
    navigationLayout: 1,
    tappingInversion: 2,
    landscapeZoom: true,
    zoomStartPosition: 1,
  );
  @override
  Future<void> setSettings(MangaReaderSettings settings) async =>
      state = settings;
}

Future<ProviderContainer> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [mangaReaderSettingsProvider.overrideWith(_Settings.new)],
      child: const MaterialApp(
        locale: Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: MangaReaderSettingsScreen(),
      ),
    ),
  );
  return ProviderScope.containerOf(
    tester.element(find.byType(MangaReaderSettingsScreen)),
  );
}

Future<void> _center(WidgetTester tester, Finder control) async {
  // The full settings screen scrolls behind a fixed header. Aligning an
  // off-screen tile to the default leading edge would tap that header.
  await Scrollable.ensureVisible(tester.element(control), alignment: .5);
  await tester.pumpAndSettle();
  expect(control.hitTestable(), findsOneWidget);
}

void main() {
  testWidgets(
    'refine C734: chrome hide sensitivity is labeled rather than numeric',
    (t) async {
      final scope = await _pump(t);
      final row = find.widgetWithText(ListTile, 'عتبة إخفاء أدوات القارئ');
      await _center(t, row);
      expect(
        find.descendant(of: row, matching: find.text('حساسية عالية')),
        findsOneWidget,
      );
      await t.tap(row);
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(RadioListTile<int>, 'حساسية منخفضة'));
      await t.pumpAndSettle();
      expect(scope.read(mangaReaderSettingsProvider).readerHideThreshold, 3);
      expect(
        find.descendant(of: row, matching: find.text('حساسية منخفضة')),
        findsOneWidget,
      );
    },
  );

  testWidgets('refine C735: initial zoom position indicates which side opens', (
    t,
  ) async {
    final scope = await _pump(t);
    final row = find.widgetWithText(ListTile, 'بداية موضع التكبير');
    await _center(t, row);
    expect(
      find.descendant(of: row, matching: find.text('اليمين')),
      findsOneWidget,
    );
    await t.tap(row);
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(RadioListTile<int>, 'الوسط'));
    await t.pumpAndSettle();
    final settings = scope.read(mangaReaderSettingsProvider);
    expect(settings.zoomStartPosition, 2);
    expect(settings.landscapeZoom, isTrue);
    expect(
      find.descendant(of: row, matching: find.text('الوسط')),
      findsOneWidget,
    );
  });

  test(
    'pref C729: global auto-scroll applies only absent a per-title override',
    () {
      final global = const MangaReaderSettings(
        autoScrollEnabled: true,
        autoScrollSpeed: 22,
      ).withMangaAutoScroll('book-a', enabled: false, speed: 7);
      final restored = MangaReaderSettings.fromJson(global.toJson());
      expect(restored.autoScrollForManga('book-a'), (
        enabled: false,
        speed: 7.0,
      ));
      expect(restored.autoScrollForManga('book-b'), (
        enabled: true,
        speed: 22.0,
      ));
    },
  );

  testWidgets(
    'pref C730: saved tap geometry is labeled and editable by its name',
    (tester) async {
      final scope = await _pump(tester);
      final row = find.widgetWithText(ListTile, 'تخطيط مناطق التنقل');
      await _center(tester, row);
      expect(
        find.descendant(of: row, matching: find.text('حرف L')),
        findsOneWidget,
      );
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(RadioListTile<int>, 'الحواف'), findsOneWidget);
      await tester.tap(find.widgetWithText(RadioListTile<int>, 'الحواف'));
      await tester.pumpAndSettle();
      expect(scope.read(mangaReaderSettingsProvider).navigationLayout, 3);
      expect(
        find.descendant(of: row, matching: find.text('الحواف')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'pref C731: tap inversion describes what it reverses and preserves the chosen layout',
    (tester) async {
      final scope = await _pump(tester);
      final row = find.widgetWithText(ListTile, 'عكس النقر');
      await _center(tester, row);
      expect(
        find.descendant(of: row, matching: find.text('عمودي')),
        findsOneWidget,
      );
      await tester.tap(row);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(RadioListTile<int>, 'كلاهما'));
      await tester.pumpAndSettle();
      expect(scope.read(mangaReaderSettingsProvider).tappingInversion, 3);
      expect(scope.read(mangaReaderSettingsProvider).navigationLayout, 1);
    },
  );

  testWidgets(
    'pref C732: turning off tap zones hides ineffective options without discarding them',
    (tester) async {
      final scope = await _pump(tester);
      final switcher = find.widgetWithText(
        SwitchListTile,
        'استخدام مناطق النقر',
      );
      await _center(tester, switcher);
      await tester.tap(switcher);
      await tester.pumpAndSettle();
      expect(scope.read(mangaReaderSettingsProvider).usePageTapZones, isFalse);
      expect(find.text('تخطيط مناطق التنقل'), findsNothing);
      expect(find.text('عكس النقر'), findsNothing);
      final settings = scope.read(mangaReaderSettingsProvider);
      expect(settings.navigationLayout, 1);
      expect(settings.tappingInversion, 2);
      await _center(tester, switcher);
      await tester.tap(switcher);
      await tester.pumpAndSettle();
      expect(find.text('تخطيط مناطق التنقل'), findsOneWidget);
      expect(find.text('عكس النقر'), findsOneWidget);
    },
  );
}
