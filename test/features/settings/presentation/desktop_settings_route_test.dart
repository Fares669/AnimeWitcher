import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/navigation/app_layout_style.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/home/presentation/home_state.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/more/presentation/more_screen.dart';
import 'package:animewitcher/features/onboarding/first_run_setup_screen.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:animewitcher/shared/widgets/app_side_menu.dart';
import 'package:animewitcher/shared/widgets/live_previews.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';

class _Preferences extends MemoryStorageService {
  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      (settings[key] ?? defaultValue) as T?;
}

class _NoCatalogs extends ExtensionManager {
  @override
  List<AnimeWitcherProvider> build() => [];
}

class _NoHome extends HomeData {
  @override
  HomeState build() => const HomeNoProvider();
}

class _NoHistory extends ContinueWatchingNotifier {
  @override
  List<HistoryItem> build() => [];
}

class _SignedOut extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

const _screen = Size(1284, 880);
const _shot = ValueKey('settings-route-capture');
final _sidebar = find.byKey(const ValueKey('desktop-settings-sidebar'));
final _settings = find.byType(SettingsScreen);
final _homeGroup = find.byKey(const ValueKey(SettingsSection.home));

Future<GoRouter> _pumpRoute(
  WidgetTester tester, {
  required String location,
  Locale locale = const Locale('ar'),
  double textScale = 1,
  Size viewport = _screen,
}) async {
  tester.view
    ..physicalSize = viewport
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final visibility = VisibilityDetectorController.instance;
  final interval = visibility.updateInterval;
  visibility.updateInterval = Duration.zero;
  addTearDown(() => visibility.updateInterval = interval);
  final storage = _Preferences()
    ..settings[FirstRunSetup.storageKey] = 'done'
    ..settings[AppLayoutStyleNotifier.storageKey] = AppLayoutStyle.dock.name;
  final router = GoRouter(
    initialLocation: location,
    navigatorKey: rootNavigatorKey,
    routes: $appRoutes,
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        extensionManagerProvider.overrideWith(_NoCatalogs.new),
        homeDataProvider.overrideWith(_NoHome.new),
        continueWatchingProvider.overrideWith(_NoHistory.new),
        animeWitcherAccountControllerProvider.overrideWith(_SignedOut.new),
      ],
      child: RepaintBoundary(
        key: _shot,
        child: MaterialApp.router(
          debugShowCheckedModeBanner: false,
          routerConfig: router,
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
          builder: textScale == 1
              ? null
              : (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(textScale)),
                  child: child!,
                ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return router;
}

Finder _header(String title) => find.descendant(
  of: find.descendant(of: _settings, matching: find.byType(AppPageAppBar)),
  matching: find.text(title),
);

void main() {
  const englishDrawerCopy = [
    'Menu',
    'Close',
    'Sign in',
    'Sync lists & progress',
    'Sign in',
    'Account',
  ];
  const arabicDrawerCopy = [
    'القائمة',
    'إغلاق',
    'تسجيل الدخول',
    'مزامنة القوائم والتقدم',
    'تسجيل الدخول',
    'الحساب',
  ];
  for (final (layout, language, copy, viewport) in const [
    ('en', 'en', englishDrawerCopy, _screen),
    ('ar', 'ar', arabicDrawerCopy, _screen),
    ('en-narrow', 'en', englishDrawerCopy, Size(360, 820)),
  ]) {
    testWidgets('signed-out drawer follows the $layout interface', (
      tester,
    ) async {
      await tester.runAsync(loadArabicSurfaceFonts);
      await _pumpRoute(
        tester,
        location: '/home',
        locale: Locale(language),
        viewport: viewport,
      );
      final home = find.byType(HomeScreen);
      expect(AppLocalizations.of(tester.element(home))!.localeName, language);
      final trigger = find
          .descendant(of: home, matching: find.byType(AppSideMenuButton))
          .hitTestable();
      final open = tester.widget<Tooltip>(
        find.descendant(of: trigger, matching: find.byType(Tooltip)),
      );
      await tester.tap(trigger);
      await tester.pumpAndSettle();

      final close = find.byKey(const ValueKey<String>('app-side-menu-close'));
      final banner = find.byKey(
        const ValueKey<String>('app-side-menu-account-banner'),
      );
      final accountCopy = tester.widgetList<Text>(
        find.descendant(of: banner, matching: find.byType(Text)),
      );
      final avatarTooltip = tester.widget<Tooltip>(
        find.descendant(of: banner, matching: find.byType(Tooltip)),
      );
      final avatarLabel = tester.widget<Semantics>(
        find.descendant(
          of: banner,
          matching: find.byWidgetPredicate(
            (widget) => widget is Semantics && widget.properties.label != null,
          ),
        ),
      );
      final observed = [
        open.message,
        tester.widget<IconButton>(close).tooltip,
        ...accountCopy.map((text) => text.data),
        avatarTooltip.message,
        avatarLabel.properties.label,
      ];
      final subtitle = find.descendant(
        of: banner,
        matching: find.text(observed[3]!),
      );
      final subtitleClipped = tester
          .renderObject<RenderParagraph>(subtitle)
          .didExceedMaxLines;
      await captureArabicSurface(tester, _shot, 'drawer-language-$layout');
      await tester.tap(close.hitTestable());
      await tester.pumpAndSettle();
      expect(find.byType(AppSideMenuPanel), findsNothing);
      expect(home.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());

      expect(observed, copy);
      expect(
        subtitleClipped,
        isFalse,
        reason: 'Show the full account subtitle.',
      );
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  }

  testWidgets(
    'large Arabic drawer labels wrap while Settings remains reachable',
    (tester) async {
      await tester.runAsync(loadArabicSurfaceFonts);
      await _pumpRoute(tester, location: '/home', textScale: 3);
      await tester.tap(
        find
            .descendant(
              of: find.byType(HomeScreen),
              matching: find.byType(AppSideMenuButton),
            )
            .hitTestable(),
      );
      await tester.pumpAndSettle();
      final drawer = find.byType(AppSideMenuPanel);
      final scroll = find.descendant(
        of: drawer,
        matching: find.byType(Scrollable),
      );
      final longRow = find.byKey(
        const ValueKey<String>('app-side-menu-page-favorite-characters'),
      );
      await tester.scrollUntilVisible(longRow, 180, scrollable: scroll);
      await tester.pumpAndSettle();
      await captureArabicSurface(tester, _shot, 'drawer-large-arabic');
      final title = find.descendant(
        of: longRow,
        matching: find.text('الشخصيات المفضلة'),
      );
      final paragraph = tester.renderObject<RenderParagraph>(title);
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(paragraph.textDirection, TextDirection.rtl);
      expect(paragraph.size.height, greaterThan(paragraph.preferredLineHeight));
      final firstWord = paragraph.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: 'الشخصيات'.length),
      );
      expect(firstWord, hasLength(1), reason: 'Do not split the Arabic word.');
      expect(longRow.hitTestable(), findsOneWidget);

      final settingsEntry = find.byKey(
        const ValueKey<String>('app-side-menu-page-settings'),
      );
      await tester.scrollUntilVisible(settingsEntry, 160, scrollable: scroll);
      await tester.pumpAndSettle();
      await tester.tap(settingsEntry.hitTestable());
      await tester.pumpAndSettle();
      expect(_header('الإعدادات'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
  testWidgets(
    'the real desktop shell opens Settings with the Arabic sidebar on the right',
    (tester) async {
      await tester.runAsync(loadArabicSurfaceFonts);
      await _pumpRoute(tester, location: '/home');
      expect(find.byType(HomeScreen), findsOneWidget);
      final menu = find
          .descendant(
            of: find.byType(HomeScreen),
            matching: find.byType(AppSideMenuButton),
          )
          .hitTestable();
      expect(menu, findsOneWidget);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      final drawer = find.byType(AppSideMenuPanel);
      final settingsEntry = find.descendant(
        of: drawer,
        matching: find.byKey(
          const ValueKey<String>('app-side-menu-page-settings'),
        ),
      );
      await tester.scrollUntilVisible(
        settingsEntry,
        160,
        scrollable: find.descendant(
          of: drawer,
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(settingsEntry.hitTestable());
      await tester.pumpAndSettle();

      expect(_header('الإعدادات'), findsOneWidget);
      expect(find.byType(MoreScreen), findsNothing);
      expect(find.text('المزيد'), findsNothing);
      expect(_sidebar, findsOneWidget);
      final destinations = find.descendant(
        of: _sidebar,
        matching: find.text('الرئيسية والتنقل'),
      );
      await tester.tap(destinations.hitTestable());
      await tester.pumpAndSettle();
      final row = find.text('تخصيص شريط المهام');
      expect(row.hitTestable(), findsOneWidget);
      expect(
        tester.getCenter(destinations.first).dx,
        greaterThan(tester.getCenter(row).dx),
      );
      final sidebarList = find
          .descendant(of: _sidebar, matching: find.byType(ListView))
          .first;
      expect(tester.getTopRight(sidebarList).dx, _screen.width);
      expect(tester.getSize(sidebarList).width, 272);
      expect(find.byType(LivePreviewFrame), findsOneWidget);
      expect(find.text('القادم قريبًا'), findsNothing);
      expect(find.text('الإحصائيات العالمية'), findsNothing);
      expect(tester.takeException(), isNull);
      await captureArabicSurface(tester, _shot, 'settings-desktop-rtl-sidebar');

      // A short split window uses the Settings index. Returning to the two
      // panes must bring back the same category, not switch to Player.
      tester.view.physicalSize = const Size(1284, 600);
      await tester.pumpAndSettle();
      expect(_sidebar, findsNothing);
      expect(_homeGroup, findsOneWidget);
      tester.view.physicalSize = _screen;
      await tester.pumpAndSettle();
      expect(_sidebar, findsOneWidget);
      expect(
        tester
            .widget<SettingsGroupPane>(find.byType(SettingsGroupPane))
            .section,
        SettingsSection.home,
      );
      expect(row.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(HomeScreen).hitTestable(), findsOneWidget);
      expect(_sidebar, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'the actual desktop Settings branch stays in one route when switching panes',
    (tester) async {
      final router = await _pumpRoute(
        tester,
        location: '/settings',
        locale: const Locale('en'),
      );
      expect(_header('Settings'), findsOneWidget);
      expect(_sidebar, findsOneWidget);
      await tester.tap(find.text('Home and navigation').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('Customize navigation'), findsOneWidget);
      expect(router.state.uri.path, '/settings');
      expect(router.canPop(), isFalse);

      tester.view.physicalSize = const Size(680, 880);
      await tester.pumpAndSettle();
      expect(_header('Settings'), findsOneWidget);
      expect(_sidebar, findsNothing);
      expect(_homeGroup, findsOneWidget);
      tester.view.physicalSize = _screen;
      await tester.pumpAndSettle();
      expect(_sidebar, findsOneWidget);
      expect(
        tester
            .widget<SettingsGroupPane>(find.byType(SettingsGroupPane))
            .section,
        SettingsSection.home,
      );
      expect(find.text('Customize navigation').hitTestable(), findsOneWidget);
      expect(router.state.uri.path, '/settings');
      expect(router.canPop(), isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'the same real route keeps the Settings list on large iOS screens',
    (tester) async {
      await _pumpRoute(tester, location: '/settings');
      expect(_header('الإعدادات'), findsOneWidget);
      expect(_sidebar, findsNothing);
      expect(_homeGroup, findsOneWidget);
      await tester.tap(_homeGroup);
      await tester.pumpAndSettle();
      expect(_header('الرئيسية والتنقل'), findsOneWidget);
      expect(find.text('تخصيص شريط المهام'), findsOneWidget);
      expect(_sidebar, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
}
