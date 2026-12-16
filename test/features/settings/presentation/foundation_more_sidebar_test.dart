import 'dart:ui' show SemanticsAction, SemanticsFlag;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/more/presentation/more_screen.dart';
import 'package:animewitcher/features/more/presentation/more_sidebar_shell.dart';
import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _LocalAccount extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

const _about = 'حول التطبيق والدعم';
const _long = 'الحساب والدعم على الموقع';
final _sidebar = find.byType(MoreSidebarShell);
final _sidebarList = find
    .descendant(of: _sidebar, matching: find.byType(ListView))
    .first;

Finder _rowLabel(String label) =>
    find.descendant(of: _sidebarList, matching: find.text(label));
Finder _row(String label) =>
    find.ancestor(of: _rowLabel(label), matching: find.byType(InkWell)).first;

Future<void> _open(
  WidgetTester t, {
  double scale = 1,
  bool reduced = false,
}) async {
  t.view.physicalSize = const Size(1024, 800);
  t.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    t.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        animeWitcherAccountControllerProvider.overrideWith(_LocalAccount.new),
        appVersionProvider.overrideWith((_) async => 'fixture version'),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            disableAnimations: reduced,
          ),
          child: child!,
        ),
        home: const MoreScreen(),
      ),
    ),
  );
  await t.pumpAndSettle();
  expect(_sidebar, findsOneWidget);
}

Future<void> _reveal(WidgetTester t, String label) async {
  final scroll = find
      .descendant(of: _sidebarList, matching: find.byType(Scrollable))
      .first;
  await t.scrollUntilVisible(
    _rowLabel(label),
    185,
    scrollable: scroll,
    maxScrolls: 20,
  );
  await Scrollable.ensureVisible(t.element(_rowLabel(label)), alignment: 0.5);
  await t.pumpAndSettle();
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
    '1160 long Arabic desktop sidebar title remains fully readable at enlarged text',
    (t) async {
      await _open(t, scale: 3);
      await _reveal(t, _long);
      final paragraph = t.renderObject<RenderParagraph>(_rowLabel(_long));
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(paragraph.size.height, greaterThan(44));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '1161 normal More sidebar rows keep a 48 logical pixel physical target',
    (t) async {
      await _open(t);
      await _reveal(t, _about);
      final row = _row(_about);
      final size = t.getSize(row);
      expect(size.height, greaterThanOrEqualTo(kMinInteractiveDimension));
      await t.tapAt(t.getRect(row).topLeft + const Offset(4, 4));
      await t.pumpAndSettle();
      expect(find.text('موقع AnimeWitcher'), findsOneWidget);
    },
  );

  testWidgets(
    '1162 published semantics reads a More sidebar destination name once',
    (t) async {
      final semantics = t.ensureSemantics();
      try {
        await _open(t);
        await _reveal(t, _about);
        final node = t.getSemantics(_row(_about));
        final data = node.getSemanticsData();
        expect(data.label, _about);
        expect(data.hasAction(SemanticsAction.tap), isTrue);
        await t.tap(_row(_about));
        await t.pumpAndSettle();
        final selected = t.getSemantics(_row(_about)).getSemanticsData();
        expect(selected.label, _about);
        expect(selected.hasFlag(SemanticsFlag.isSelected), isTrue);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    '1163 reduced motion snaps More sidebar affordances but keeps actions usable',
    (t) async {
      await _open(t, reduced: true);
      await _reveal(t, _about);
      final effects = t
          .widgetList<AnimatedContainer>(
            find.descendant(
              of: _row(_about),
              matching: find.byType(AnimatedContainer),
            ),
          )
          .toList();
      expect(effects, hasLength(2));
      expect(
        effects.every((effect) => effect.duration == Duration.zero),
        isTrue,
      );
      await t.tap(_row(_about));
      await t.pumpAndSettle();
      expect(find.text('موقع AnimeWitcher'), findsOneWidget);
    },
  );

  testWidgets(
    '1164 standard sidebar selection remains animated and still opens the correct pane',
    (t) async {
      await _open(t);
      await _reveal(t, _about);
      final duration = t
          .widgetList<AnimatedContainer>(
            find.descendant(
              of: _row(_about),
              matching: find.byType(AnimatedContainer),
            ),
          )
          .first
          .duration;
      expect(duration, const Duration(milliseconds: 130));
      await t.tap(_row(_about));
      await t.pumpAndSettle();
      expect(find.text('موقع AnimeWitcher'), findsOneWidget);
    },
  );
}
