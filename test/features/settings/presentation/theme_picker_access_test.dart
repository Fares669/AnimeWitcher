import 'dart:ui' show Tristate;

import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/theme/theme_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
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

ThemeData _theme(AppThemeStyle style) => switch (style) {
  AppThemeStyle.dark => AppTheme.createDarkTheme(null),
  AppThemeStyle.light => AppTheme.createLightTheme(null),
  _ => AppTheme.createPaletteTheme(AppTheme.paletteFor(style)!),
};

Future<MemoryStorageService> _open(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double scale = 1,
  TargetPlatform platform = TargetPlatform.iOS,
  AppThemeStyle initial = AppThemeStyle.dark,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = platform;
  addTearDown(() {
    tester.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  final storage = MemoryStorageService();
  await storage.setString(AppThemeStyleNotifier.storageKey, initial.name);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        extensionManagerProvider.overrideWith(_NoCatalogs.new),
      ],
      child: Consumer(
        builder: (context, ref, _) => MaterialApp(
          locale: const Locale('ar'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: _theme(ref.watch(appThemeStyleProvider)),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Consumer(
            builder: (context, ref, _) => Scaffold(
              body: ListView(
                children: [
                  SettingsScreen.buildSection(
                    context,
                    ref,
                    SettingsSection.appearance,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return storage;
}

Finder _chip(AppThemeStyle style) =>
    find.widgetWithText(ChoiceChip, style.label());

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

  testWidgets('F10K-001 selected appearance has a visible non-colour cue', (
    tester,
  ) async {
    await _open(tester, initial: AppThemeStyle.light);
    Finder mark(AppThemeStyle style) => find.descendant(
      of: _chip(style),
      matching: find.byIcon(Icons.check_rounded),
    );
    expect(mark(AppThemeStyle.light), findsOneWidget);
    expect(mark(AppThemeStyle.dark), findsNothing);
    final check = tester.widget<Icon>(mark(AppThemeStyle.light));
    final parent = find
        .ancestor(
          of: mark(AppThemeStyle.light),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Container &&
                widget.decoration is BoxDecoration &&
                (widget.decoration! as BoxDecoration).shape == BoxShape.circle,
          ),
        )
        .first;
    final fill =
        (tester.widget<Container>(parent).decoration! as BoxDecoration).color!;
    expect(_contrast(check.color!, fill), greaterThanOrEqualTo(4.5));
    await tester.tap(_chip(AppThemeStyle.amoled));
    await tester.pumpAndSettle();
    expect(mark(AppThemeStyle.light), findsNothing);
    expect(mark(AppThemeStyle.amoled), findsOneWidget);
  });

  testWidgets('F10K-002 all Arabic labels fit at 248dp and 320% text', (
    tester,
  ) async {
    await _open(tester, size: const Size(248, 960), scale: 3.2);
    final failures = <String>[];
    for (final style in AppThemeStyle.values) {
      final label = find.text(style.label());
      final paragraph = tester.renderObject<RenderParagraph>(label);
      final last = style.label().length;
      final paragraphSize = paragraph.size;
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: last),
      );
      if (paragraph.didExceedMaxLines ||
          boxes.isEmpty ||
          boxes.any(
            (box) =>
                box.left < -0.5 ||
                box.top < -0.5 ||
                box.right > paragraphSize.width + .5 ||
                box.bottom > paragraphSize.height + .5,
          )) {
        failures.add('${style.label()} ($paragraphSize)');
      }
    }
    // Count this as one failure, not nine variants of the same layout defect.
    expect(failures, isEmpty, reason: 'Missing or clipped Arabic label pixels');
    expect(tester.takeException(), isNull);
  });

  testWidgets('F10K-003 compact desktop gives touch 48dp appearance targets', (
    tester,
  ) async {
    final storage = await _open(
      tester,
      size: const Size(700, 640),
      platform: TargetPlatform.windows,
    );
    final rect = tester.getRect(_chip(AppThemeStyle.ocean));
    expect(rect.width, greaterThanOrEqualTo(48));
    expect(
      rect.height,
      greaterThanOrEqualTo(48),
      reason: 'Dense Flutter desktop defaults do not have a padded hit region.',
    );
    await tester.tapAt(Offset(rect.center.dx, rect.top + 2));
    await tester.pumpAndSettle();
    expect(storage.getString(AppThemeStyleNotifier.storageKey), 'ocean');
  });

  testWidgets(
    'F10K-004 the picker still announces one choice and applies it in place',
    (tester) async {
      final storage = await _open(tester);
      final darkBefore = tester.getSemantics(_chip(AppThemeStyle.dark));
      expect(
        darkBefore.getSemanticsData().flagsCollection.isSelected,
        Tristate.isTrue,
      );
      await tester.tap(_chip(AppThemeStyle.ocean));
      await tester.pumpAndSettle();
      final dark = tester.getSemantics(_chip(AppThemeStyle.dark));
      final ocean = tester.getSemantics(_chip(AppThemeStyle.ocean));
      expect(
        dark.getSemanticsData().flagsCollection.isSelected,
        Tristate.isFalse,
      );
      expect(
        ocean.getSemanticsData().flagsCollection.isSelected,
        Tristate.isTrue,
      );
      expect(ocean.label, 'محيطي');
      expect(storage.getString(AppThemeStyleNotifier.storageKey), 'ocean');
      expect(find.byType(AlertDialog), findsNothing);
    },
  );
}
