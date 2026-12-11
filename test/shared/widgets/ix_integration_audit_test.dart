import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/navigation/app_layout_style.dart';
import 'package:animewitcher/core/navigation/taskbar_destination.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/news/presentation/news_list_screen.dart';
import 'package:animewitcher/features/onboarding/first_run_setup_screen.dart';
import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_dialogs.dart';
import 'package:animewitcher/features/settings/presentation/widgets/taskbar_customization_dialog.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/app_navigation_bars.dart';
import 'package:animewitcher/shared/widgets/app_scaffold.dart';
import 'package:animewitcher/shared/widgets/app_side_menu.dart';
import 'package:animewitcher/shared/widgets/custom_bottom_nav.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import '../../support/memory_storage_service.dart';

class _LocalStore extends MemoryStorageService {
  _LocalStore() {
    settings[FirstRunSetup.storageKey] = 'done';
    settings[AppLayoutStyleNotifier.storageKey] = AppLayoutStyle.sideRail.name;
  }

  final starts = <String>[];
  final hidden = <String>{};
  List<String> order = [...defaultTaskbarOrderIds];

  @override
  List<String> getTaskbarOrder() => [...order];

  @override
  Set<String> getHiddenTaskbarItems() => {...hidden};

  @override
  Future<void> setDefaultHomeScreen(String path) async {
    starts.add(path);
    settings['default_home_screen'] = path;
  }

  @override
  Future<void> setTaskbarOrder(List<String> value) async => order = [...value];

  @override
  Future<void> setHiddenTaskbarItems(Set<String> value) async {
    hidden
      ..clear()
      ..addAll(value);
  }
}

class _LocalAccount extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

const _pickStart = 'choose-start-fixture';
const _editOrder = 'edit-order-fixture';
const _openPreferences = 'open-preferences-fixture';
const _startSearchDraft = 'open-search-draft-fixture';
const _textKey = ValueKey('route-draft-field');

Future<({GoRouter router, _LocalStore storage})> _mount(
  WidgetTester t, {
  String initial = '/home',
}) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  addTearDown(() {
    t.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  final storage = _LocalStore();
  final paths = [
    '/home',
    '/search',
    '/library',
    '/downloads',
    '/settings',
    '/manga',
  ];
  final router = GoRouter(
    initialLocation: initial,
    routes: [
      GoRoute(
        path: '/preferences',
        builder: (_, _) => const _Branch('/settings'),
      ),
      StatefulShellRoute(
        navigatorContainerBuilder: AppScaffold.buildBranchContainer,
        builder: (_, _, shell) => AppScaffold(navigationShell: shell),
        branches: [
          for (final path in paths)
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: path,
                  builder: (context, _) => _Branch(path),
                  routes: [
                    if (path == '/search')
                      GoRoute(
                        path: 'draft',
                        builder: (_, _) => const _SearchDraft(),
                      ),
                  ],
                ),
              ],
            ),
        ],
      ),
    ],
  );
  addTearDown(router.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        animeWitcherAccountControllerProvider.overrideWith(_LocalAccount.new),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      ),
    ),
  );
  await t.pumpAndSettle();
  return (router: router, storage: storage);
}

class _Branch extends ConsumerWidget {
  const _Branch(this.path);
  final String path;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    body: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AppSideMenuButton(),
          Text('fixture branch $path'),
          if (path == '/home')
            TextButton(
              onPressed: () => context.push('/preferences'),
              child: const Text(_openPreferences),
            ),
          if (path == '/settings') ...[
            TextButton(
              onPressed: () => showDefaultHomeScreenDialog(
                context,
                ref,
                ref.read(generalSettingsProvider).defaultHomeScreen,
              ),
              child: const Text(_pickStart),
            ),
            TextButton(
              onPressed: () {
                final settings = ref.read(generalSettingsProvider);
                showTaskbarCustomizationDialog(
                  context,
                  ref,
                  settings.taskbarOrder,
                  settings.hiddenTaskbarItems,
                );
              },
              child: const Text(_editOrder),
            ),
          ],
          if (path == '/search')
            TextButton(
              onPressed: () => context.push('/search/draft'),
              child: const Text(_startSearchDraft),
            ),
        ],
      ),
    ),
  );
}

class _SearchDraft extends StatefulWidget {
  const _SearchDraft();

  @override
  State<_SearchDraft> createState() => _SearchDraftState();
}

class _SearchDraftState extends State<_SearchDraft> {
  final draft = TextEditingController();

  @override
  void dispose() {
    draft.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Padding(
      padding: const EdgeInsets.all(36),
      child: TextField(key: _textKey, controller: draft),
    ),
  );
}

Future<void> _tapText(WidgetTester t, String label) async {
  await t.tap(find.text(label).hitTestable());
  await t.pumpAndSettle();
}

Future<void> _dock(WidgetTester t, TaskbarDestination destination) async {
  final dock = find.byType(CustomBottomNavBar);
  final control = find
      .descendant(of: dock, matching: find.byIcon(destination.icon))
      .hitTestable();
  expect(control, findsOneWidget);
  await t.tap(control);
  await t.pumpAndSettle();
}

Future<void> _chooseStart(WidgetTester t, String route) async {
  await _tapText(t, _pickStart);
  final choice = find
      .byWidgetPredicate((w) => w is RadioListTile<String> && w.value == route)
      .hitTestable();
  expect(choice, findsOneWidget);
  await t.tap(choice);
  await t.pumpAndSettle();
  expect(find.byType(AlertDialog), findsNothing);
}

String _path(GoRouter router) {
  final configuration = router.routerDelegate.currentConfiguration;
  final last = configuration.last;
  // Imperatively pushed details/settings need not update the browser URL.
  return last is ImperativeRouteMatch
      ? last.matches.uri.path
      : configuration.uri.path;
}

Finder get _draft => find.byKey(_textKey);

class _LocalLauncher extends UrlLauncherPlatform {
  final held = Completer<bool>();
  final urls = <String>[];

  @override
  Null get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) {
    urls.add(url);
    return held.future;
  }
}

Future<void> _launchFixtureRoute(
  WidgetTester t,
  WidgetBuilder route, {
  Size size = const Size(390, 844),
  FakeViewPadding safe = const FakeViewPadding(),
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  t.view.padding = safe;
  t.view.viewPadding = safe;
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  addTearDown(() {
    t.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        appVersionProvider.overrideWith((_) async => 'fixture version'),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () =>
                    Navigator.of(context)
                        .push(MaterialPageRoute<void>(builder: route)),
                child: const Text('open-overlay-fixture'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await _tapText(t, 'open-overlay-fixture');
}

Future<void> _hideSearch(WidgetTester t) async {
  final toggle = find
      .descendant(
        of: find.byKey(const ValueKey('search')),
        matching: find.byType(SwitchListTile),
      )
      .hitTestable();
  expect(toggle, findsOneWidget);
  expect(t.widget<SwitchListTile>(toggle).value, isTrue);
  await t.tap(toggle);
  await t.pumpAndSettle();
  expect(t.widget<SwitchListTile>(toggle).value, isFalse);
}

void main() {
  testWidgets(
    'IX01 shell Back honors the latest real Settings default without a premature redirect',
    (t) async {
      final (:router, :storage) = await _mount(t);
      await _tapText(t, _openPreferences);
      await _chooseStart(t, '/downloads');
      expect(storage.starts, ['/downloads']);
      expect(_path(router), '/preferences');
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(_path(router), '/home');
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(_path(router), '/downloads');
      expect(find.text('fixture branch /downloads'), findsOneWidget);
    },
  );

  testWidgets(
    'IX02 saving a real taskbar reorder restores an existing nested route and its draft',
    (t) async {
      final (:router, :storage) = await _mount(t, initial: '/search');
      await _tapText(t, _startSearchDraft);
      await t.enterText(_draft, 'مسودة محلية محفوظة');
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      final liveDraft = t.state(find.byType(_SearchDraft));
      final initialOrder = [...storage.order];
      await _dock(t, TaskbarDestination.home);
      await _tapText(t, _openPreferences);
      await _tapText(t, _editOrder);
      final list = t.widget<ReorderableListView>(
        find.byType(ReorderableListView),
      );
      // Both Flutter contracts move the first entry down one slot:
      // onReorder's historical insertion index counts the removed item.
      if (list.onReorderItem case final reorder?) {
        reorder(0, 1);
      } else {
        // ignore: deprecated_member_use
        list.onReorder!(0, 2);
      }
      await t.pumpAndSettle();
      await _tapText(t, 'حفظ');
      expect(storage.order, isNot(initialOrder));
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(_path(router), '/home');
      await _dock(t, TaskbarDestination.search);
      expect(_path(router), '/search/draft');
      expect(t.state(find.byType(_SearchDraft)), same(liveDraft));
      expect(
        t.widget<TextField>(_draft).controller!.text,
        'مسودة محلية محفوظة',
      );
    },
  );

  testWidgets(
    'IX03 shell Back dismisses a real drawer before returning to the changed start tab',
    (t) async {
      final (:router, :storage) = await _mount(t);
      await _tapText(t, _openPreferences);
      await _chooseStart(t, '/downloads');
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(_path(router), '/home');
      final button = find
          .byKey(const ValueKey<String>('app-side-menu-button'))
          .hitTestable();
      await t.tap(button);
      await t.pumpAndSettle();
      final scrim = find.byKey(const ValueKey<String>('app-side-menu-scrim'));
      expect(scrim, findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(scrim, findsNothing);
      expect(_path(router), '/home');
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(_path(router), '/downloads');
      expect(storage.starts, ['/downloads']);
    },
  );

  testWidgets(
    'IX04 an in-use child navigator survives dock to tablet rail to dock viewport changes',
    (t) async {
      final (:router, storage: _) = await _mount(t, initial: '/search');
      expect(find.byType(CustomBottomNavBar), findsOneWidget);
      await _tapText(t, _startSearchDraft);
      await t.enterText(_draft, 'قصاصة محلية');
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      final foreground = t.state(find.byType(_SearchDraft));

      t.view.physicalSize = const Size(1050, 720);
      await t.pumpAndSettle();
      expect(find.byType(AppSideRail), findsOneWidget);
      expect(_path(router), '/search/draft');
      expect(t.state(find.byType(_SearchDraft)), same(foreground));
      t.view.physicalSize = const Size(390, 844);
      await t.pumpAndSettle();
      expect(find.byType(CustomBottomNavBar), findsOneWidget);
      expect(_path(router), '/search/draft');
      expect(t.state(find.byType(_SearchDraft)), same(foreground));
      expect(t.widget<TextField>(_draft).controller!.text, 'قصاصة محلية');
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'IX05 Arabic News Back remains a physical left-edge action inside asymmetric cutouts',
    (t) async {
      var reads = 0;
      await _launchFixtureRoute(
        t,
        (_) => NewsListScreen(
          initialItems: const [],
          initialHasMore: false,
          loadPage: (offset, limit) async {
            reads++;
            return const ProviderNewsPage(
              items: [],
              nextOffset: 0,
              hasMore: false,
            );
          },
        ),
        size: const Size(844, 390),
        safe: const FakeViewPadding(left: 64, right: 12, top: 24),
      );
      final back = find.byType(AppBackButton).hitTestable();
      final rect = t.getRect(back);
      expect(rect.left, greaterThanOrEqualTo(64));
      expect(rect.right, lessThan(844 / 4));
      await t.tap(back);
      await t.pumpAndSettle();
      expect(find.text('open-overlay-fixture'), findsOneWidget);
      expect(reads, 0);
    },
  );

  testWidgets(
    'IX06 a failed external handler cannot publish stale feedback into a reopened About route',
    (t) async {
      final launcher = _LocalLauncher();
      final previous = UrlLauncherPlatform.instance;
      UrlLauncherPlatform.instance = launcher;
      addTearDown(() => UrlLauncherPlatform.instance = previous);
      await _launchFixtureRoute(
        t,
        (_) => Consumer(
          builder: (context, ref, _) => Scaffold(
            body: ListView(
              children: [
                SettingsScreen.buildSection(
                  context,
                  ref,
                  SettingsSection.about,
                ),
              ],
            ),
          ),
        ),
      );
      await _tapText(t, 'موقع AnimeWitcher');
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('open-overlay-fixture'), findsOneWidget);
      launcher.held.completeError(
        PlatformException(code: 'fixture-only late handler failure'),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await _tapText(t, 'open-overlay-fixture');
      expect(find.text('موقع AnimeWitcher'), findsOneWidget);
      expect(find.textContaining('تعذّر فتح الرابط'), findsNothing);
      expect(launcher.urls, ['https://www.animewitcher.com']);
    },
  );

  testWidgets(
    'IX07 hiding a saved start resolves the new leading visible tab before shell Back',
    (t) async {
      final (:router, :storage) = await _mount(t);
      await _tapText(t, _openPreferences);
      await _chooseStart(t, '/search');
      expect(storage.starts, ['/search']);
      await _tapText(t, _editOrder);
      final list = t.widget<ReorderableListView>(
        find.byType(ReorderableListView),
      );
      final oldIndex = storage.order.indexOf(TaskbarDestination.downloads.id);
      expect(oldIndex, greaterThan(0));
      if (list.onReorderItem case final reorder?) {
        reorder(oldIndex, 0);
      } else {
        // ignore: deprecated_member_use
        list.onReorder!(oldIndex, 0);
      }
      await t.pumpAndSettle();
      await _hideSearch(t);
      await _tapText(t, 'حفظ');
      expect(storage.order.first, 'downloads');
      expect(storage.hidden, contains('search'));
      expect(storage.starts, ['/search', '/downloads']);
      expect(_path(router), '/preferences');
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(_path(router), '/home');
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(_path(router), '/downloads');
      expect(find.text('fixture branch /downloads'), findsOneWidget);
    },
  );

  testWidgets(
    'IX08 hiding Search in the dock preserves the fixed drawer Manga search shortcut',
    (t) async {
      final (:router, :storage) = await _mount(t);
      await _tapText(t, _openPreferences);
      await _tapText(t, _editOrder);
      await _hideSearch(t);
      await _tapText(t, 'حفظ');
      expect(storage.hidden, contains('search'));
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      final dock = find.byType(CustomBottomNavBar);
      final dockSearch = find.descendant(
        of: dock,
        matching: find.byIcon(TaskbarDestination.search.icon),
      );
      expect(dock, findsOneWidget);
      expect(dockSearch, findsNothing);
      final provider = ProviderScope.containerOf(
        t.element(dock),
        listen: false,
      );
      expect(provider.read(searchDomainProvider), SearchDomain.anime);
      await t.tap(
        find.byKey(const ValueKey('app-side-menu-button')).hitTestable(),
      );
      await t.pumpAndSettle();
      final manga = find.byKey(
        const ValueKey('app-side-menu-page-manga-search'),
      );
      await t.ensureVisible(manga);
      await t.pumpAndSettle();
      await t.tap(manga.hitTestable());
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('app-side-menu-scrim')), findsNothing);
      expect(_path(router), '/search');
      expect(provider.read(searchDomainProvider), SearchDomain.manga);
      expect(find.text('fixture branch /search'), findsOneWidget);
    },
  );
}
