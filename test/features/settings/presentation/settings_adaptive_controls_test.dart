import 'dart:ui' as ui;

import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/features/settings/presentation/cache_provider.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'settings_navigation.dart';

class _Preferences extends MemoryStorageService {
  @override
  Future<void> setTaskbarOrder(List<String> value) async =>
      settings['taskbarOrder'] = List<String>.of(value);
  @override
  Future<void> setHiddenTaskbarItems(Set<String> value) async =>
      settings['hiddenTabs'] = Set<String>.of(value);
  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      (settings[key] ?? defaultValue) as T?;
  @override
  Future<void> setPlayerSetting(String key, dynamic value) async =>
      settings[key] = value;
}

Future<ProviderContainer> _open(WidgetTester t, {double scale = 1}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(390, 844);
  addTearDown(t.view.reset);
  final container = ProviderContainer(
    overrides: [
      storageServiceProvider.overrideWithValue(_Preferences()),
      appVersionProvider.overrideWith((_) async => 'نسخة تجريبية'),
      cacheSizeProvider.overrideWith((_) async => 0),
    ],
  );
  addTearDown(container.dispose);
  await container
      .read(generalSettingsProvider.notifier)
      .setAutoSelectStreamSource(true);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: AppTheme.createLightTheme(null),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const SettingsScreen(),
                  ),
                ),
                child: const Text('الإعدادات'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('الإعدادات'));
  await t.pumpAndSettle();
  return container;
}

Finder get _settingsScroll => find
    .descendant(
      of: find.byType(SettingsScreen),
      matching: find.byType(Scrollable),
    )
    .first;

Future<void> _reach(WidgetTester t, Finder row) async {
  await t.scrollUntilVisible(row, 380, scrollable: _settingsScroll);
  await Scrollable.ensureVisible(t.element(row), alignment: .5);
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

  testWidgets(
    'Categories have headings for navigating the actual settings route',
    (t) async {
      await _open(t);
      expect(
        t
            .getSemantics(find.text('المشاهدة والقراءة').first)
            .getSemanticsData()
            .flagsCollection
            .isHeader,
        isTrue,
      );
    },
  );

  testWidgets('the complete chosen server order stays visible at 200 percent', (
    t,
  ) async {
    final container = await _open(t, scale: 2);
    const order = ['KF', 'PD', 'SF', 'MF', 'GF', 'ST'];
    await container
        .read(generalSettingsProvider.notifier)
        .setStreamServerPriority(order);
    await openSettingsSection(t, SettingsSection.sources);
    final row = find.byKey(const ValueKey('settings-server-priority'));
    await _reach(t, row);
    final value = order.join(' ← ');
    final displayValue = order.map((entry) => '\u2068$entry\u2069').join(' · ');
    final text = find.descendant(of: row, matching: find.text(displayValue));
    expect(text.hitTestable(), findsOneWidget);
    expect(t.getSemantics(text).label, contains(value));
    // Text wraps the RichText in a Semantics node for the spoken order.
    final richText = find.descendant(of: text, matching: find.byType(RichText));
    final p = t.renderObject<RenderParagraph>(richText);
    expect(p.didExceedMaxLines, isFalse, reason: value);
    final viewport = t.getRect(_settingsScroll).inflate(.01);
    Rect? previous;
    for (final entry in order) {
      final start = displayValue.indexOf(entry);
      final boxes = p.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: start + entry.length),
      );
      expect(boxes, hasLength(1), reason: 'Keep the code $entry together.');
      final bounds = boxes.single.toRect().shift(p.localToGlobal(Offset.zero));
      expect(viewport.contains(bounds.topLeft), isTrue, reason: entry);
      expect(viewport.contains(bounds.bottomRight), isTrue, reason: entry);
      if (previous != null) {
        expect(
          bounds.center.dy > previous.center.dy ||
              (bounds.center.dy == previous.center.dy &&
                  bounds.center.dx < previous.center.dx),
          isTrue,
          reason: '$entry should read after the preceding code in RTL.',
        );
      }
      previous = bounds;
    }
    await t.tap(find.text('أولوية السيرفرات').hitTestable());
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('category captions keep readable contrast in the light theme', (
    t,
  ) async {
    await _open(t);
    final heading = find.text('المشاهدة والقراءة').first;
    final el = t.element(heading);
    final bg = Theme.of(el).scaffoldBackgroundColor;
    final fg = Color.alphaBlend(t.widget<Text>(heading).style!.color!, bg);
    final ratio = (bg.computeLuminance() + .05) / (fg.computeLuminance() + .05);
    expect(ratio, greaterThanOrEqualTo(4.5));
  });

  testWidgets(
    'taskbar help scrolls away so the final item is editable in short landscape',
    (t) async {
      final container = await _open(t, scale: 1.75);
      await openSettingsSection(t, SettingsSection.home);
      final row = find.widgetWithText(ListTile, 'تخصيص شريط المهام');
      await _reach(t, row);
      await t.tap(find.text('تخصيص شريط المهام').hitTestable().first);
      await t.pumpAndSettle();
      t.view.physicalSize = const Size(690, 350);
      await t.pumpAndSettle();
      final list = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(ReorderableListView),
      );
      final scrolling = find
          .descendant(of: list, matching: find.byType(Scrollable))
          .first;
      final last = find.descendant(of: list, matching: find.text('التنزيلات'));
      await t.scrollUntilVisible(
        last,
        150,
        scrollable: scrolling,
        maxScrolls: 12,
      );
      final toggle = find.descendant(
        of: find.widgetWithText(Card, 'التنزيلات'),
        matching: find.byType(Switch),
      );
      expect(
        find.textContaining('اسحب المقبض أو اضغط عليه').hitTestable(),
        findsNothing,
        reason: 'Help must scroll out of the way, rather than take up the small editing area.',
      );
      await Scrollable.ensureVisible(t.element(last), alignment: .5);
      await t.pumpAndSettle();
      // SwitchListTile makes the *whole labeled row* the hit target.
      expect(last.hitTestable(), findsOneWidget);
      final prior = t.widget<Switch>(toggle).value;
      await t.tap(last);
      await t.pumpAndSettle();
      expect(t.widget<Switch>(toggle).value, !prior);
      await t.tap(find.text('حفظ').hitTestable());
      await t.pumpAndSettle();
      expect(
        container
            .read(generalSettingsProvider)
            .hiddenTaskbarItems
            .contains('downloads'),
        prior,
      );
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'each editable taskbar switch names the destination it controls',
    (t) async {
      final container = await _open(t);
      final saved = Set<String>.of(
        container.read(generalSettingsProvider).hiddenTaskbarItems,
      );
      await openSettingsSection(t, SettingsSection.home);
      final launcher = find.widgetWithText(ListTile, 'تخصيص شريط المهام');
      await _reach(t, launcher);
      await t.tap(find.text('تخصيص شريط المهام').hitTestable().first);
      await t.pumpAndSettle();
      final card = find.widgetWithText(Card, 'الرئيسية');
      final toggle = find.descendant(of: card, matching: find.byType(Switch));
      final info = t.getSemantics(toggle).getSemanticsData();
      expect(info.label, contains('الرئيسية'));
      expect(info.hasAction(ui.SemanticsAction.tap), isTrue);
      final initial = t.widget<Switch>(toggle).value;
      await t.tap(find.descendant(of: card, matching: find.text('الرئيسية')));
      await t.pumpAndSettle();
      expect(t.widget<Switch>(toggle).value, !initial);
      await t.tap(find.text('إلغاء'));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(container.read(generalSettingsProvider).hiddenTaskbarItems, saved);
    },
  );
  testWidgets(
    'stream ordering leaves usable scrolling rows and Cancel in short landscape',
    (t) async {
      final container = await _open(t, scale: 2);
      await openSettingsSection(t, SettingsSection.sources);
      final row = find.byKey(const ValueKey('settings-quality-priority'));
      await _reach(t, row);
      await t.tap(find.text('أولوية الجودة').hitTestable());
      await t.pumpAndSettle();
      final order = container
          .read(generalSettingsProvider)
          .streamQualityPriority;
      t.view.physicalSize = const Size(640, 350);
      await t.pumpAndSettle();
      final list = find.byType(ReorderableListView);
      final scroll = find
          .descendant(of: list, matching: find.byType(Scrollable))
          .first;
      final end = find.byKey(ValueKey('stream-priority-${order.last}'));
      await t.scrollUntilVisible(end, 160, scrollable: scroll, maxScrolls: 12);
      expect(t.getSize(scroll).height, greaterThanOrEqualTo(48));
      expect(find.text('إلغاء').hitTestable(), findsOneWidget);
      await t.tap(find.text('إلغاء'));
      await t.pumpAndSettle();
      expect(
        container.read(generalSettingsProvider).streamQualityPriority,
        order,
      );
      expect(t.takeException(), isNull);
    },
  );
}
