import 'dart:ui' show SemanticsAction, Tristate;

import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/navigation/app_layout_style.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/theme/theme_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_layout_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _NoCatalogs extends ExtensionManager {
  @override
  List<AnimeWitcherProvider> build() => const [];
}

Future<MemoryStorageService> _open(
  WidgetTester tester, {
  Size size = const Size(960, 840),
  double scale = 1,
  bool reduceMotion = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  addTearDown(() {
    tester.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  final storage = MemoryStorageService();
  await storage.setString(
    AppThemeStyleNotifier.storageKey,
    AppThemeStyle.light.name,
  );
  await storage.setString(
    AppLayoutStyleNotifier.storageKey,
    AppLayoutStyle.dock.name,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        extensionManagerProvider.overrideWith(_NoCatalogs.new),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: AppTheme.createLightTheme(null),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            disableAnimations: reduceMotion,
          ),
          child: child!,
        ),
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: ListView(
              children: [
                SettingsScreen.buildSection(
                  context,
                  ref,
                  SettingsSection.general,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await _openDialog(tester);
  return storage;
}

Future<void> _openDialog(WidgetTester tester) async {
  final opener = find.text('شكل التطبيق');
  await tester.ensureVisible(opener);
  await tester.pumpAndSettle();
  await tester.tap(opener);
  await tester.pumpAndSettle();
  expect(find.byType(AlertDialog), findsOneWidget);
}

Finder _card(AppLayoutStyle style) => find.byWidgetPredicate(
  (widget) => widget is AppLayoutOptionCard && widget.style == style,
);

Finder _cardText(AppLayoutStyle choice) =>
    find.descendant(of: _card(choice), matching: find.text(choice.label()));

double _paintedBorderWidth(WidgetTester tester, AppLayoutStyle style) {
  final border = find
      .descendant(
        of: _card(style),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is DecoratedBox &&
              widget.decoration is BoxDecoration &&
              (widget.decoration as BoxDecoration).border is Border,
        ),
      )
      .first;
  final decoration = tester.widget<DecoratedBox>(border).decoration;
  return ((decoration as BoxDecoration).border! as Border).top.width;
}

double _contrast(Color foreground, Color background) {
  final a = foreground.computeLuminance();
  final b = background.computeLuminance();
  return a > b ? (a + .05) / (b + .05) : (b + .05) / (a + .05);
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
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  testWidgets('F10K-005 a screen reader knows which layout card is selected', (
    tester,
  ) async {
    await _open(tester);
    final dock = _cardText(AppLayoutStyle.dock);
    final side = _cardText(AppLayoutStyle.sideRail);
    final dockBefore = tester.getSemantics(dock).getSemanticsData();
    final sideBefore = tester.getSemantics(side).getSemanticsData();
    expect(dockBefore.flagsCollection.isSelected, Tristate.isTrue);
    expect(dockBefore.label, contains('الشريط السفلي'));
    expect(dockBefore.hasAction(SemanticsAction.tap), isTrue);
    expect(sideBefore.flagsCollection.isSelected, Tristate.isFalse);
    await tester.tap(side);
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(dock).flagsCollection.isSelected,
      Tristate.isFalse,
    );
    expect(
      tester.getSemantics(side).flagsCollection.isSelected,
      Tristate.isTrue,
    );
  });

  testWidgets(
    'F10K-006 selected layout mark is distinguishable on light glass',
    (tester) async {
      await _open(tester);
      final mark = find.descendant(
        of: _card(AppLayoutStyle.dock),
        matching: find.byIcon(Icons.check_circle_rounded),
      );
      final icon = tester.widget<Icon>(mark);
      final theme = Theme.of(tester.element(mark));
      final backdrop = Color.alphaBlend(
        theme.dialogTheme.backgroundColor!,
        theme.scaffoldBackgroundColor,
      );
      expect(_contrast(icon.color!, backdrop), greaterThanOrEqualTo(3.0));
    },
  );

  testWidgets(
    'F10K-007 large text keeps every Arabic layout explanation readable',
    (tester) async {
      await _open(tester, size: const Size(820, 700), scale: 3.2);
      final clipped = <String>[];
      for (final style in AppLayoutStyle.values) {
        final label = find.text(style.description());
        await tester.ensureVisible(label);
        await tester.pumpAndSettle();
        final paragraph = tester.renderObject<RenderParagraph>(label);
        if (paragraph.didExceedMaxLines) clipped.add(style.label());
      }
      expect(
        clipped,
        isEmpty,
        reason: 'One scale condition, not one case per choice.',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'F10K-008 Reduce Motion changes the selected outline without a tween',
    (tester) async {
      await _open(tester, reduceMotion: true);
      expect(_paintedBorderWidth(tester, AppLayoutStyle.sideRail), 1);
      await tester.tap(_cardText(AppLayoutStyle.sideRail));
      await tester.pump();
      expect(
        _paintedBorderWidth(tester, AppLayoutStyle.sideRail),
        closeTo(2, 0.001),
      );
      expect(
        _paintedBorderWidth(tester, AppLayoutStyle.dock),
        closeTo(1, 0.001),
      );
    },
  );

  testWidgets('F10K-009 picking a layout still saves only after Apply', (
    tester,
  ) async {
    final storage = await _open(tester);
    final key = AppLayoutStyleNotifier.storageKey;
    await tester.tap(_cardText(AppLayoutStyle.sideRail));
    await tester.pumpAndSettle();
    expect(storage.getString(key), AppLayoutStyle.dock.name);
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(storage.getString(key), AppLayoutStyle.dock.name);
    await _openDialog(tester);
    await tester.tap(_cardText(AppLayoutStyle.topBar));
    await tester.pumpAndSettle();
    await tester.tap(find.text('تطبيق'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(storage.getString(key), AppLayoutStyle.topBar.name);
  });
}
