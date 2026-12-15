import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/theme/theme_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_seasons_bar.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _Preferences extends GeneralSettingsNotifier {
  final writes = <Set<String>>[];

  @override
  GeneralSettings build() => const GeneralSettings();

  @override
  Future<void> setTaskbarPreferences(
    List<String> order,
    Set<String> hidden,
  ) async {
    writes.add(Set.of(hidden));
    state = state.copyWith(taskbarOrder: order, hiddenTaskbarItems: hidden);
  }
}

class _Appearance extends AppThemeStyleNotifier {
  @override
  AppThemeStyle build() => AppThemeStyle.dark;
}

class _Seasons extends SeasonsBarStyleNotifier {
  @override
  SeasonsBarStyle build() => SeasonsBarStyle.cards;
}

class _NoCatalogs extends ExtensionManager {
  @override
  List<AnimeWitcherProvider> build() => const [];
}

const _title = 'تخصيص شريط المهام';

Future<_Preferences> _open(WidgetTester tester, Size size, double scale) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    tester.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  final prefs = _Preferences();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        generalSettingsProvider.overrideWith(() => prefs),
        appThemeStyleProvider.overrideWith(_Appearance.new),
        seasonsBarStyleProvider.overrideWith(_Seasons.new),
        extensionManagerProvider.overrideWith(_NoCatalogs.new),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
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
  final opener = find.widgetWithText(ListTile, _title);
  await tester.ensureVisible(opener);
  await tester.pumpAndSettle();
  await tester.tap(opener.hitTestable());
  await tester.pumpAndSettle();
  expect(find.byType(AlertDialog), findsOneWidget);
  return prefs;
}

Finder _lastVisibility() => find.descendant(
  of: find.byKey(const ValueKey('downloads')),
  matching: find.byType(SwitchListTile),
);

Finder _dialogText(String text) =>
    find.descendant(of: find.byType(AlertDialog), matching: find.text(text));

bool _isFocused(WidgetTester tester, Finder target) {
  if (target.evaluate().isEmpty) return false;
  final element = tester.element(target);
  final focus = FocusManager.instance.primaryFocus?.context;
  var inside = identical(focus, element);
  focus?.visitAncestorElements((ancestor) {
    inside |= identical(ancestor, element);
    return !inside;
  });
  return inside;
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

  testWidgets(
    'F10K-028 a compact taskbar draft keeps its last visibility control reachable',
    (tester) async {
      final prefs = await _open(tester, const Size(320, 300), 3.2);
      final overflow = tester.takeException();
      final list = find.byType(ReorderableListView);
      final height = tester.getSize(list).height;
      expect(
        height,
        greaterThanOrEqualTo(kMinInteractiveDimension),
        reason:
            'The taskbar visibility viewport must fit a control: got ${height}dp.',
      );
      expect(overflow, isNull);
      final last = _lastVisibility();
      for (var i = 0; i < 24 && !_isFocused(tester, last); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
      }
      expect(
        _isFocused(tester, last),
        isTrue,
        reason: 'The last visibility row must be reachable by keyboard.',
      );
      expect(last.hitTestable(), findsOneWidget);
      expect(tester.widget<SwitchListTile>(last).value, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(last).value, isFalse);
      expect(prefs.writes, isEmpty);
      await tester.tap(_dialogText('إلغاء').hitTestable());
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(prefs.writes, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'F10K-029 normal taskbar editor keeps its fixed title and staged Save',
    (tester) async {
      final prefs = await _open(tester, const Size(390, 780), 1);
      expect(
        tester.widget<AlertDialog>(find.byType(AlertDialog)).title,
        isA<Text>(),
      );
      final viewport = find.byType(ReorderableListView);
      expect(
        tester.getRect(_dialogText(_title)).bottom,
        lessThan(tester.getRect(viewport).top),
      );
      final last = _lastVisibility();
      await tester.ensureVisible(last);
      await tester.pumpAndSettle();
      await tester.tap(last.hitTestable());
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(last).value, isFalse);
      expect(prefs.writes, isEmpty);
      await tester.tap(_dialogText('حفظ').hitTestable());
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(prefs.writes, [contains('downloads')]);
      expect(tester.takeException(), isNull);
    },
  );
}
