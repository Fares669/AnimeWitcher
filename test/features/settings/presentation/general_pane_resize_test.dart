import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/anime3rb_account_models.dart';
import 'package:animewitcher/core/account/anime3rb_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/witanime_account_models.dart';
import 'package:animewitcher/core/account/witanime_account_service.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/navigation/app_layout_style.dart';
import 'package:animewitcher/core/network/dio_client_provider.dart';
import 'package:animewitcher/core/providers/interface_effects_provider.dart';
import 'package:animewitcher/core/providers/locale_provider.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/theme/theme_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_seasons_bar.dart';
import 'package:animewitcher/features/more/presentation/more_screen.dart';
import 'package:animewitcher/features/more/presentation/more_sidebar_shell.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/live_previews.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _SignedOut extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

// More initially draws its signed-out pane. Neither placeholder can restore a
// session or contact a backend; nothing in this fixture activates that pane.
class _NoAnime3rb extends ChangeNotifier implements Anime3rbAccountService {
  @override
  Anime3rbProfile? get profile => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoWitanime extends ChangeNotifier implements WitanimeAccountService {
  @override
  WitanimeProfile? get profile => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoCatalogs extends ExtensionManager {
  @override
  List<AnimeWitcherProvider> build() => const [];
}

class _General extends GeneralSettingsNotifier {
  @override
  GeneralSettings build() =>
      const GeneralSettings(autoSelectStreamSource: true);
}

// The real General pane renders the chosen language, but this layout
// fixture never reads or writes preferences.
class _LayoutLocale extends LocaleNotifier {
  @override
  AppLanguage build() => AppLanguage.arabic;
}

// General shows the real toggles. This layout-only fixture keeps them on
// without relaxing its no-storage guard.
class _LayoutEffect extends InterfaceEffectPreference {
  _LayoutEffect() : super('layout-fixture-only');

  @override
  bool build() => true;
}

class _Theme extends AppThemeStyleNotifier {
  @override
  AppThemeStyle build() => AppThemeStyle.dark;
}

class _Seasons extends SeasonsBarStyleNotifier {
  @override
  SeasonsBarStyle build() => SeasonsBarStyle.cards;
}

class _Layout extends AppLayoutStyleNotifier {
  @override
  AppLayoutStyle build() => AppLayoutStyle.dock;
}

const _narrow = Size(1160, 660);
const _wide = Size(1560, 660);
final _sidebar = find.byType(MoreSidebarShell);
final _paneList = find.descendant(
  of: find.byType(MorePaneScope),
  matching: find.byType(ListView),
);
final _paneScroll = find.descendant(
  of: _paneList,
  matching: find.byType(Scrollable),
);
final _row = find.descendant(
  of: _paneList,
  matching: find.widgetWithText(SettingsTile, 'تخصيص شريط المهام'),
);
final _previews = find.byType(LivePreviewFrame);

ScrollPosition _position(WidgetTester t) =>
    t.state<ScrollableState>(_paneScroll).position;

bool _inside(FocusNode node, Element row) {
  var found = false;
  node.context?.visitAncestorElements((element) {
    found |= identical(element, row);
    return !found;
  });
  return found;
}

Future<List<String>> _showGeneral(WidgetTester t) async {
  t.view.physicalSize = _narrow;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final blocked = <String>[];
  Never forbid(String resource) {
    blocked.add(resource);
    throw StateError('Unexpected resource in the layout fixture: $resource');
  }

  await t.pumpWidget(
    ProviderScope(
      overrides: [
        animeWitcherAccountControllerProvider.overrideWith(_SignedOut.new),
        animeWitcherAccountServiceProvider.overrideWith(
          (_) => forbid('account service'),
        ),
        anime3rbAccountServiceProvider.overrideWith((ref) {
          final placeholder = _NoAnime3rb();
          ref.onDispose(placeholder.dispose);
          return placeholder;
        }),
        witanimeAccountServiceProvider.overrideWith((ref) {
          final placeholder = _NoWitanime();
          ref.onDispose(placeholder.dispose);
          return placeholder;
        }),
        storageServiceProvider.overrideWith((_) => forbid('local storage')),
        secureTokenStorageProvider.overrideWith((_) => forbid('token storage')),
        dioClientProvider.overrideWith((_) => forbid('app transport')),
        extensionManagerProvider.overrideWith(_NoCatalogs.new),
        generalSettingsProvider.overrideWith(_General.new),
        localeProvider.overrideWith(_LayoutLocale.new),
        interfaceBlurProvider.overrideWith(_LayoutEffect.new),
        cardFlightAnimationsProvider.overrideWith(_LayoutEffect.new),
        appThemeStyleProvider.overrideWith(_Theme.new),
        seasonsBarStyleProvider.overrideWith(_Seasons.new),
        appLayoutStyleProvider.overrideWith(_Layout.new),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.windows),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(2),
            disableAnimations: true,
          ),
          child: child!,
        ),
        home: const MoreScreen(),
      ),
    ),
  );
  await t.pumpAndSettle();
  final sidebarList = find
      .descendant(of: _sidebar, matching: find.byType(ListView))
      .first;
  final general = find.descendant(
    of: sidebarList,
    matching: find.text('الرئيسية والتنقل'),
  );
  final scroll = find
      .descendant(of: sidebarList, matching: find.byType(Scrollable))
      .first;
  await t.scrollUntilVisible(general, 180, scrollable: scroll, maxScrolls: 12);
  await t.tap(general.hitTestable());
  await t.pumpAndSettle();
  expect(_paneList, findsOneWidget);
  expect(_row, findsOneWidget);
  expect(t.takeException(), isNull);
  expect(blocked, isEmpty);
  return blocked;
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
    'F10K-036 Home preview resize keeps the current settings row and focus',
    (t) async {
      final blocked = await _showGeneral(t);
      final row = t.element(_row);
      final focus = FocusScope.of(row).descendants.singleWhere(
        (node) =>
            !node.skipTraversal && node.canRequestFocus && _inside(node, row),
      );
      focus.requestFocus();
      FocusManager.instance.applyFocusChangesIfNeeded();
      await t.pumpAndSettle();
      final initial = _position(t).pixels;
      expect(initial, greaterThan(48));
      expect(_row.hitTestable(), findsOneWidget);
      expect(focus.hasPrimaryFocus, isTrue);

      t.view.physicalSize = _wide;
      await t.pumpAndSettle();
      final expanded = _position(t).pixels;
      expect(
        expanded,
        closeTo(initial, 0.1),
        reason:
            'Opening the previews moved the Home list from ${initial}dp to ${expanded}dp.',
      );
      expect(focus.hasPrimaryFocus, isTrue);
      expect(_row.hitTestable(), findsOneWidget);

      t.view.physicalSize = _narrow;
      await t.pumpAndSettle();
      expect(_position(t).pixels, closeTo(initial, 0.1));
      expect(focus.hasPrimaryFocus, isTrue);
      expect(_row.hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
      expect(blocked, isEmpty);
    },
  );

  testWidgets(
    'F10K-037 Home previews are still built only above their pane breakpoint',
    (t) async {
      final blocked = await _showGeneral(t);
      expect(_previews, findsNothing);
      expect(_position(t).pixels, 0);
      t.view.physicalSize = _wide;
      await t.pumpAndSettle();
      expect(_previews, findsOneWidget);
      expect(find.byType(SeasonsBarPagePreview), findsNothing);
      expect(_position(t).pixels, 0);
      t.view.physicalSize = _narrow;
      await t.pumpAndSettle();
      expect(_previews, findsNothing);
      expect(_position(t).pixels, 0);
      expect(t.takeException(), isNull);
      expect(blocked, isEmpty);
    },
  );
}
