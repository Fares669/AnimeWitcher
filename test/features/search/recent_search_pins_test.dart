import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/search/data/recent_searches.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_start_page.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/debug_shots.dart';
import '../../support/memory_storage_service.dart';

const _recentsKey = RecentSearches.storageKey;
const _pinsKey = RecentSearches.pinsStorageKey;
const _qaCanvas = ValueKey('recent-search-render-canvas');

class _Prefs extends MemoryStorageService {
  _Prefs(Iterable<String> recents) {
    settings[_recentsKey] = jsonEncode(recents.toList());
  }

  final writes = <String>[];
  bool rejectPins = false;

  @override
  Future<void> setString(String key, String? value) async {
    writes.add(key);
    if (key == _pinsKey && rejectPins) throw StateError('inert rejection');
    await super.setString(key, value);
  }
}

ProviderContainer _container(_Prefs prefs) {
  final container = ProviderContainer(
    overrides: [storageServiceProvider.overrideWithValue(prefs)],
  );
  addTearDown(container.dispose);
  return container;
}

Future<void> _open(
  WidgetTester tester,
  ProviderContainer container, {
  ValueChanged<String>? onSelected,
  double textScale = 1,
  Locale locale = const Locale('ar'),
  bool light = false,
  Size viewport = const Size(320, 620),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = viewport;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: light
            ? AppTheme.createLightTheme(null)
            : AppTheme.createDarkTheme(null),
        builder: (context, navigator) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: RepaintBoundary(key: _qaCanvas, child: navigator!),
        ),
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) {
              final history = ref.read(recentSearchesProvider.notifier);
              return SingleChildScrollView(
                child: SearchStartPage(
                  recents: ref.watch(recentSearchesProvider),
                  pinned: ref.watch(recentSearchPinsProvider),
                  onRecent: onSelected ?? (_) {},
                  onClearRecents: () => unawaited(history.clear()),
                  onRemoveRecent: (value) => unawaited(history.remove(value)),
                  onTogglePin: (value) {
                    final result = history.togglePin(value);
                    if (result != null) unawaited(result);
                  },
                ),
              );
            },
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _pin(String name) => find.byKey(ValueKey('search-recent-pin-$name'));
Finder _chip(String name) => find.byKey(ValueKey('search-recent-$name'));

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _capture(WidgetTester tester, String filename) async {
  final dir = debugShotDirectory();
  if (dir == null) return;
  final canvas = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_qaCanvas),
  );
  await tester.runAsync(() async {
    final image = await canvas.toImage(pixelRatio: 2);
    try {
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File('${dir.path}/$filename.png')
          .writeAsBytes(png.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final fonts = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      fonts.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await fonts.load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  test(
    'pinning never replaces an existing slot and age-out does not drop pins',
    () async {
      final prefs = _Prefs(['ملحمة', 'مغامرة', 'ون بيس', 'أول بحث']);
      final app = _container(prefs);
      final history = app.read(recentSearchesProvider.notifier);
      for (final query in ['مغامرة', 'ون بيس', 'أول بحث']) {
        expect(await history.togglePin(query), true);
      }
      expect(history.togglePin('ملحمة'), isNull);
      expect(app.read(recentSearchPinsProvider), [
        'أول بحث',
        'ون بيس',
        'مغامرة',
      ]);
      expect(prefs.writes, everyElement(_pinsKey));
      for (var n = 0; n < recentSearchesMax + 5; n++) {
        history.record('بحث رقم $n');
      }
      expect(await history.retrySave(), true);
      expect(app.read(recentSearchesProvider), isNot(contains('أول بحث')));
      final restored = _container(prefs);
      expect(restored.read(recentSearchPinsProvider), [
        'أول بحث',
        'ون بيس',
        'مغامرة',
      ]);
      expect(
        restored.read(recentSearchesProvider),
        hasLength(recentSearchesMax),
      );
      expect(jsonDecode(prefs.getString(_recentsKey)!), isA<List<dynamic>>());
    },
  );

  test(
    'clear leaves pins; deleting a pinned search removes both matching values',
    () async {
      final prefs = _Prefs(['One Piece', 'ون بيس', 'آخر بحث']);
      final app = _container(prefs);
      final history = app.read(recentSearchesProvider.notifier);
      expect(await history.togglePin(' one piece '), true);
      expect(await history.clear(), true);
      expect(app.read(recentSearchesProvider), ['One Piece']);
      expect(app.read(recentSearchPinsProvider), ['One Piece']);
      expect(await history.remove(' ONE PIECE '), true);
      final restored = _container(prefs);
      expect(restored.read(recentSearchesProvider), isEmpty);
      expect(restored.read(recentSearchPinsProvider), isEmpty);
    },
  );

  test('a rejected pin save can retry the latest snapshot without rewriting history', () async {
    final prefs = _Prefs(['نور', 'قمر'])..rejectPins = true;
    final app = _container(prefs);
    final history = app.read(recentSearchesProvider.notifier);
    expect(await history.togglePin('قمر'), false);
    expect(prefs.getString(_pinsKey), isNull);
    expect(app.read(recentSearchPinsProvider), ['قمر']);
    prefs.rejectPins = false;
    expect(await history.togglePin('نور'), true);
    expect(await history.retrySave(), true);
    expect(jsonDecode(prefs.getString(_pinsKey)!), ['نور', 'قمر']);
    expect(prefs.writes, [_pinsKey, _pinsKey]);
    expect(jsonDecode(prefs.getString(_recentsKey)!), ['نور', 'قمر']);
  });

  testWidgets('Arabic pin action moves one chip to the front and can unpin', (
    tester,
  ) async {
    final app = _container(_Prefs(['مسلسل', 'ون بيس']));
    final chosen = <String>[];
    await _open(tester, app, onSelected: chosen.add, textScale: 2.5);
    await _tap(tester, _pin('ون بيس'));
    expect(app.read(recentSearchPinsProvider), ['ون بيس']);
    expect(find.byTooltip('إلغاء تثبيت «ون بيس»'), findsOneWidget);
    expect(find.byTooltip('تثبيت «ون بيس»'), findsNothing);
    expect(_chip('ون بيس'), findsOneWidget);
    await _tap(tester, _chip('ون بيس'));
    expect(chosen, ['ون بيس']);
    expect(find.text('مسح غير المثبّت'), findsOneWidget);
    await _tap(tester, _pin('ون بيس'));
    expect(app.read(recentSearchPinsProvider), isEmpty);
    expect(find.text('مسح الكل'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('clear non-pins retains an individually removable pinned chip', (
    tester,
  ) async {
    final prefs = _Prefs(['مسلسل', 'ون بيس']);
    final app = _container(prefs);
    await _open(tester, app);
    await _tap(tester, _pin('ون بيس'));
    await _tap(tester, find.text('مسح غير المثبّت'));
    expect(_chip('مسلسل'), findsNothing);
    expect(_chip('ون بيس'), findsOneWidget);
    expect(find.text('مسح غير المثبّت'), findsNothing);
    await _tap(
      tester,
      find.byTooltip('إزالة «ون بيس» من عمليات البحث الأخيرة'),
    );
    expect(find.byType(SearchStartPage), findsOneWidget);
    expect(_chip('ون بيس'), findsNothing);
    expect(app.read(recentSearchPinsProvider), isEmpty);
    expect(app.read(recentSearchesProvider), isEmpty);
  });

  testWidgets(
    'English pin and remove controls preserve the exact saved search text',
    (tester) async {
      const query = 'ون بيس';
      final app = _container(_Prefs(['Naruto', query]));
      final chosen = <String>[];
      await _open(
        tester,
        app,
        locale: const Locale('en'),
        onSelected: chosen.add,
      );
      expect(find.byTooltip('Pin “$query”'), findsOneWidget);
      await _tap(tester, _pin(query));
      expect(find.byTooltip('Unpin “$query”'), findsOneWidget);
      expect(
        find.byTooltip('Remove “$query” from recent searches'),
        findsOneWidget,
      );
      expect(find.text('Clear unpinned'), findsOneWidget);
      expect(app.read(recentSearchPinsProvider), [query]);
      await _tap(tester, _chip(query));
      expect(chosen, [query]);
    },
    // The feature patch is independently usable on the Arabic-only base.
    skip: !AppLocalizations.supportedLocales.contains(const Locale('en')),
  );

  for (final (locale, scale, light) in [
    (const Locale('ar'), 3.2, false),
    (const Locale('en'), 2.2, true),
  ]) {
    testWidgets(
      'Design QA: ${locale.languageCode} keyboard pin stays visible after moving',
      (tester) async {
        final arabic = locale.languageCode == 'ar';
        final query = arabic
            ? 'الرحلة إلى مدينة الغيوم الهادئة'
            : 'Flight to the City of Quiet Clouds';
        final prefs = _Prefs([
          for (var index = 1; index <= 6; index++)
            arabic
                ? 'قصة الأنمي ذات الفصول الطويلة $index'
                : 'An animated story with long chapters $index',
          query,
        ]);
        final app = _container(prefs);
        await _open(
          tester,
          app,
          locale: locale,
          textScale: scale,
          light: light,
          viewport: const Size(320, 520),
        );
        final button = _pin(query);
        final beforeIcon = find.descendant(
          of: button,
          matching: find.byIcon(Icons.push_pin_outlined),
        );
        expect(
          find.byTooltip(arabic ? 'تثبيت «$query»' : 'Pin “$query”'),
          findsOneWidget,
        );
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        expect(button.hitTestable(), findsOneWidget);
        final focus = Focus.of(tester.element(beforeIcon));
        focus.requestFocus();
        FocusManager.instance.applyFocusChangesIfNeeded();
        await tester.pumpAndSettle();
        expect(focus.hasPrimaryFocus, isTrue);
        final before = tester.getRect(button);
        expect(before.width, greaterThanOrEqualTo(48));
        expect(before.height, greaterThanOrEqualTo(48));
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(app.read(recentSearchPinsProvider), [query]);
        expect(focus.hasPrimaryFocus, isTrue);
        expect(
          find.byTooltip(arabic ? 'إلغاء تثبيت «$query»' : 'Unpin “$query”'),
          findsOneWidget,
        );
        final after = tester.getRect(button);
        debugPrint(
          'Pinned focus ${locale.languageCode} before=$before after=$after',
        );
        await _capture(tester, 'pins-focused-${locale.languageCode}');
        expect(button.hitTestable(), findsOneWidget);
        expect(prefs.writes, [_pinsKey]);
        expect(tester.takeException(), isNull);
      },
      skip: !AppLocalizations.supportedLocales.contains(locale),
    );
  }

  testWidgets(
    'Design QA: pinned icon on the light rail has sufficient contrast',
    (tester) async {
      const query = 'ون بيس';
      final app = _container(_Prefs([query, 'القمر']));
      await _open(
        tester,
        app,
        light: true,
        textScale: 2.2,
        viewport: const Size(320, 520),
      );
      await _tap(tester, _pin(query));
      final selectedGlyph = find.descendant(
        of: _pin(query),
        matching: find.byIcon(Icons.push_pin_rounded),
      );
      final icon = tester.widget<Icon>(selectedGlyph);
      final context = tester.element(selectedGlyph);
      final foreground = icon.color ?? IconTheme.of(context).color!;
      final surface = Theme.of(context).scaffoldBackgroundColor;
      final levels = [
        surface.computeLuminance() + 0.05,
        foreground.computeLuminance() + 0.05,
      ]..sort();
      final contrast = levels.last / levels.first;
      debugPrint(
        'Light pinned glyph contrast ${contrast.toStringAsFixed(3)}:1',
      );
      final data = tester.getSemantics(_pin(query)).getSemanticsData();
      expect([data.label, data.tooltip], contains('إلغاء تثبيت «$query»'));
      expect(data.hasAction(ui.SemanticsAction.tap), isTrue);
      await _capture(tester, 'pins-light-contrast-ar');
      expect(contrast, greaterThanOrEqualTo(3));
    },
  );
}
