import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/navigation/taskbar_destination.dart';
import 'package:animewitcher/core/providers/anime_data_source_settings_provider.dart';
import 'package:animewitcher/core/providers/locale_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/theme/theme_provider.dart';
import 'package:animewitcher/core/utils/window_controls_inset.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_seasons_bar.dart';
import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/features/settings/presentation/cache_provider.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/app_language_tile.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/phone_fixed_side_menu.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../home/presentation/discovery/phone_render.dart';
import '../../../support/memory_storage_service.dart';
import 'settings_navigation.dart';

class _LocalSettings extends MemoryStorageService {
  _LocalSettings(String? initial) {
    if (initial != null) settings['language'] = initial;
  }

  final writes = <String>[];
  bool failNext = false;

  @override
  String getLanguage() => getString('language') ?? 'ar';

  @override
  Future<void> setLanguage(String value) async {
    writes.add(value);
    if (failNext) {
      failNext = false;
      throw StateError('synthetic write failure');
    }
    await setString('language', value);
  }
}

class _General extends GeneralSettingsNotifier {
  @override
  GeneralSettings build() => const GeneralSettings();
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

class _Player extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();
}

class _Images extends AnimeDataSourceSettingsNotifier {
  @override
  AnimeDataSourceSettings build() => const AnimeDataSourceSettings();
}

const _settingsFromMenu = ValueKey<String>('language-fixture-menu-settings');

Future<void> _launch(
  WidgetTester tester,
  _LocalSettings storage, {
  Size size = const Size(390, 820),
  double scale = 1,
  ThemeData? theme,
}) async {
  final oldPlatform = debugDefaultTargetPlatformOverride;
  final oldWindowGap = debugWindowControlsInsetOverride;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  debugWindowControlsInsetOverride = 0;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.padding = const FakeViewPadding(top: 28);
  addTearDown(() {
    debugDefaultTargetPlatformOverride = oldPlatform;
    debugWindowControlsInsetOverride = oldWindowGap;
    tester.view.reset();
    tester.platformDispatcher.clearLocalesTestValue();
  });
  await useDiscoveryFonts(tester);
  await tester.pumpWidget(
    RepaintBoundary(
      key: phoneRegion,
      child: ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          generalSettingsProvider.overrideWith(_General.new),
          appThemeStyleProvider.overrideWith(_Appearance.new),
          seasonsBarStyleProvider.overrideWith(_Seasons.new),
          activeProviderProvider.overrideWithValue(null),
          extensionManagerProvider.overrideWith(_NoCatalogs.new),
          playerSettingsProvider.overrideWith(_Player.new),
          animeDataSourceSettingsProvider.overrideWith(_Images.new),
          appVersionProvider.overrideWith((_) async => 'test-only'),
          cacheSizeProvider.overrideWith((_) async => 0),
        ],
        child: Consumer(
          builder: (context, ref, _) => MaterialApp(
            locale: ref.watch(localeProvider).localeOverride,
            localeListResolutionCallback: resolveAppLocale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: (theme ?? AppTheme.createDarkTheme(null)).copyWith(
              platform: TargetPlatform.iOS,
            ),
            debugShowCheckedModeBanner: false,
            builder: (context, navigator) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: navigator!,
            ),
            home: Consumer(
              builder: (context, ref, _) {
                // Use the real entries and Settings navigation action, but
                // omit the account/network surface of the production drawer.
                final entries = phoneFixedSideMenuEntries(
                  context,
                  ref,
                  currentBranchIndex: TaskbarDestination.home.branchIndex,
                  onDestination: (_) {},
                );
                return Scaffold(
                  body: ListView(
                    children: [
                      for (final entry in entries.where(
                        (e) => const {
                          'home',
                          'library',
                          'settings',
                        }.contains(e.id),
                      ))
                        TextButton(
                          key: ValueKey<String>(
                            'language-fixture-menu-${entry.id}',
                          ),
                          onPressed: entry.onTap,
                          child: Text(entry.label),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openSettings(WidgetTester tester) async {
  await tester.tap(find.byKey(_settingsFromMenu));
  await tester.pumpAndSettle();
  expect(find.byType(SettingsScreen), findsOneWidget);
  await openSettingsSection(tester, SettingsSection.appearance);
}

Future<void> _openPicker(WidgetTester tester) async {
  final target = find.byKey(appLanguageTileKey);
  if (target.hitTestable().evaluate().isEmpty) {
    // Settings scrolls behind a fixed app bar. Aligning the tile at the
    // viewport origin puts it under the bar instead of revealing it.
    await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
    await tester.pumpAndSettle();
  }
  expect(target.hitTestable(), findsOneWidget);
  await tester.tap(target);
  await tester.pumpAndSettle();
  expect(find.byKey(appLanguagePickerKey), findsOneWidget);
}

Finder _option(String preference) =>
    find.byKey(ValueKey('app-language-$preference'));

Future<void> _choose(WidgetTester tester, String preference) async {
  final target = _option(preference);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
  expect(tester.widget<RadioListTile<AppLanguage>>(target).selected, isTrue);
}

Future<void> _save(WidgetTester tester, String name) async {
  final save = find.widgetWithText(FilledButton, name);
  expect(save.hitTestable(), findsOneWidget);
  await tester.tap(save);
  await tester.pumpAndSettle();
  expect(find.byKey(appLanguagePickerKey), findsNothing);
}

BuildContext _tileContext(WidgetTester tester) =>
    tester.element(find.byKey(appLanguageTileKey));

({Color fill, Color text, String? font}) _paintedOption(
  WidgetTester tester,
  Finder option,
) {
  final label = find.descendant(of: option, matching: find.byType(Text));
  final paragraph = tester.renderObject<RenderParagraph>(label);
  Color? fill;
  tester.element(label).visitAncestorElements((element) {
    final widget = element.widget;
    if (widget is Material && widget.type == MaterialType.card) {
      fill = widget.color;
      return false;
    }
    return true;
  });
  return (
    fill: fill!,
    text: paragraph.text.style!.color!,
    font: paragraph.text.style!.fontFamily,
  );
}

double _contrast(Color fill, Color text) {
  final a = fill.computeLuminance();
  final b = text.computeLuminance();
  return a > b ? (a + 0.05) / (b + 0.05) : (b + 0.05) / (a + 0.05);
}

void main() {
  for (final (language, theme, scale) in [
    ('ar', AppTheme.createLightTheme(null), 2.4),
    ('en', AppTheme.createPaletteTheme(AppTheme.oceanPalette), 2.4),
  ]) {
    testWidgets('App language design: compact $language radio readability', (
      tester,
    ) async {
      final storage = _LocalSettings(language);
      await _launch(
        tester,
        storage,
        size: const Size(320, 550),
        scale: scale,
        theme: theme,
      );
      await _openSettings(tester);
      await _openPicker(tester);
      final selected = _option(language);
      final paint = _paintedOption(tester, selected);
      final contrast = _contrast(paint.fill, paint.text);
      debugPrint(
        'LANGUAGE_DESIGN $language scale=$scale selectedContrast='
        '${contrast.toStringAsFixed(2)}:1 font=${paint.font}',
      );
      await captureDiscovery(tester, 'language-design-320-$language');
      expect(
        tester.widget<RadioListTile<AppLanguage>>(selected).selected,
        true,
      );
      expect(tester.getSize(selected).height, greaterThanOrEqualTo(48));
      expect(paint.font, AppTheme.appFontFamily);
      expect(contrast, greaterThanOrEqualTo(4.5));
      await _choose(tester, 'system');
      await _save(tester, language == 'ar' ? 'حفظ' : 'Save');
      expect(storage.writes, ['system']);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'App language settings: drawer, active Settings route, and device locale update',
    (tester) async {
      tester.platformDispatcher.localesTestValue = [const Locale('en', 'GB')];
      final storage = _LocalSettings(null);
      await _launch(tester, storage);
      expect(find.text('الرئيسية'), findsOneWidget);
      expect(find.text('الإعدادات'), findsOneWidget);
      await _openSettings(tester);
      final settingsRoute = ModalRoute.of(
        tester.element(find.byType(SettingsScreen)),
      );
      expect(Directionality.of(_tileContext(tester)), TextDirection.rtl);
      expect(find.text('اللغة'), findsOneWidget);

      await _openPicker(tester);
      expect(
        tester.widget<RadioListTile<AppLanguage>>(_option('ar')).selected,
        isTrue,
      );
      expect(find.text('حسب لغة الجهاز'), findsOneWidget);
      final englishAutonym = find.descendant(
        of: _option('en'),
        matching: find.text('English'),
      );
      expect(
        tester.widget<Text>(englishAutonym).textDirection,
        TextDirection.ltr,
      );
      expect(tester.widget<Text>(englishAutonym).textAlign, TextAlign.right);
      await captureDiscovery(tester, 'app-language-picker-ar');
      await _choose(tester, 'en');
      expect(storage.writes, isEmpty);
      await _save(tester, 'حفظ');
      expect(storage.getLanguage(), 'en');
      expect(storage.writes, ['en']);
      expect(
        ModalRoute.of(tester.element(find.byType(SettingsScreen))),
        same(settingsRoute),
      );
      expect(Localizations.localeOf(_tileContext(tester)), const Locale('en'));
      expect(Directionality.of(_tileContext(tester)), TextDirection.ltr);
      expect(find.text('Appearance and language'), findsOneWidget);
      expect(find.text('Language'), findsOneWidget);
      expect(
        find.text('Current theme: Dark'),
        findsNothing,
      ); // standard text does not need a summary
      await captureDiscovery(tester, 'app-language-settings-en');

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);
      await openSettingsSection(tester, SettingsSection.sources);
      final provider = find.text('AnimeWitcher');
      await Scrollable.ensureVisible(tester.element(provider), alignment: 0.5);
      await tester.pumpAndSettle();
      expect(provider.hitTestable(), findsOneWidget);
      expect(
        tester.renderObject<RenderParagraph>(provider).didExceedMaxLines,
        isFalse,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Home'), findsOneWidget);
      expect(find.text('Library'), findsOneWidget);
      expect(find.text('Settings'), findsOneWidget);
      await _openSettings(tester);
      await _openPicker(tester);
      expect(
        tester.widget<RadioListTile<AppLanguage>>(_option('en')).selected,
        isTrue,
      );
      expect(find.text('Use device language'), findsOneWidget);
      await captureDiscovery(tester, 'app-language-picker-en');

      await _choose(tester, 'system');
      await _save(tester, 'Save');
      expect(storage.getLanguage(), 'system');
      expect(Directionality.of(_tileContext(tester)), TextDirection.ltr);
      tester.platformDispatcher.localesTestValue = [const Locale('ar', 'EG')];
      await tester.pumpAndSettle();
      expect(Directionality.of(_tileContext(tester)), TextDirection.rtl);
      expect(find.text('المظهر واللغة'), findsOneWidget);
      expect(storage.writes, ['en', 'system']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'App language settings: cancellation and save failure keep Arabic unchanged',
    (tester) async {
      final storage = _LocalSettings('ar');
      await _launch(tester, storage);
      await _openSettings(tester);
      await _openPicker(tester);
      await _choose(tester, 'en');
      await tester.tap(find.widgetWithText(TextButton, 'إلغاء'));
      await tester.pumpAndSettle();
      expect(storage.writes, isEmpty);
      expect(find.text('اللغة'), findsOneWidget);

      storage.failNext = true;
      await _openPicker(tester);
      await _choose(tester, 'en');
      await tester.tap(find.widgetWithText(FilledButton, 'حفظ').hitTestable());
      await tester.pumpAndSettle();
      expect(find.byKey(appLanguagePickerKey), findsOneWidget);
      expect(find.text('تعذّر حفظ اللغة. حاول مرة أخرى.'), findsOneWidget);
      expect(storage.getLanguage(), 'ar');
      expect(Directionality.of(_tileContext(tester)), TextDirection.rtl);
      expect(storage.writes, ['en']);
      expect(
        tester.widget<RadioListTile<AppLanguage>>(_option('en')).selected,
        isTrue,
      );
      await tester.tap(find.widgetWithText(TextButton, 'إلغاء').hitTestable());
      await tester.pumpAndSettle();
      expect(find.byKey(appLanguagePickerKey), findsNothing);
      expect(storage.getLanguage(), 'ar');
      expect(storage.writes, ['en']);
    },
  );

  testWidgets(
    'App language settings: enlarged English controls are readable and keep Arabic autonym',
    (tester) async {
      final storage = _LocalSettings('en');
      await _launch(tester, storage, size: const Size(320, 550), scale: 2.4);
      await _openSettings(tester);
      await _openPicker(tester);
      final english = find.text('English');
      final arabic = find.text('العربية');
      final system = find.text('Use device language');
      expect(english, findsWidgets);
      expect(tester.widget<Text>(arabic).textDirection, TextDirection.rtl);
      expect(tester.widget<Text>(arabic).textAlign, TextAlign.left);
      await tester.ensureVisible(system);
      await tester.pumpAndSettle();
      expect(system.hitTestable(), findsOneWidget);
      expect(
        tester.renderObject<RenderParagraph>(system).didExceedMaxLines,
        isFalse,
      );
      await _choose(tester, 'ar');
      await _save(tester, 'Save');
      expect(storage.getLanguage(), 'ar');
      expect(Directionality.of(_tileContext(tester)), TextDirection.rtl);
      expect(tester.takeException(), isNull);
    },
  );
}
