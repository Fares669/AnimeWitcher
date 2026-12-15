import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/anime3rb_account_models.dart';
import 'package:animewitcher/core/account/anime3rb_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/witanime_account_models.dart';
import 'package:animewitcher/core/account/witanime_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/navigation/app_layout_style.dart';
import 'package:animewitcher/core/navigation/taskbar_destination.dart';
import 'package:animewitcher/core/network/dio_client_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/theme/theme_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_seasons_bar.dart';
import 'package:animewitcher/features/more/presentation/alphabetical_anime_catalog.dart';
import 'package:animewitcher/features/more/presentation/more_screen.dart';
import 'package:animewitcher/features/more/presentation/more_sidebar_shell.dart';
import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/app_side_menu.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:animewitcher/shared/widgets/phone_fixed_side_menu.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

const _first = 'ألف';
const _second = 'باء';
const _third = 'جيم';
const _fourth = 'دال';

MultimediaItem _item(String id, String title) => MultimediaItem(
  url: 'https://animewitcher.com/watch/fixture-$id',
  posterUrl: '',
  provider: animeWitcherNativeProviderId,
  title: title,
  contentType: MultimediaContentType.anime,
);

final _results = [
  _item('a', _first),
  _item('b', _second),
  _item('c', _third),
  _item('d', _fourth),
];

typedef _Request = ({
  String query,
  String sort,
  int offset,
  int limit,
  CancelToken token,
});

final class _CatalogFake extends Fake implements AnimeWitcherProvider {
  _CatalogFake(this.packageName, this.respond);

  @override
  final String packageName;
  final FutureOr<ProviderMediaPage> Function(_Request) respond;
  final requests = <_Request>[];

  @override
  String get name => packageName;

  @override
  bool get hasSearch => true;

  @override
  int get searchPageSize => 30;

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async {
    final read = (
      query: query,
      sort: filters.sort,
      offset: offset,
      limit: limit,
      token: cancelToken!,
    );
    requests.add(read);
    return respond(read);
  }
}

class _Registry extends ExtensionManager {
  _Registry(this.entries);
  final List<AnimeWitcherProvider> entries;

  @override
  List<AnimeWitcherProvider> build() => entries;
}

class _Active extends ActiveProvider {
  _Active(this.current);
  final AnimeWitcherProvider current;

  @override
  AnimeWitcherProvider build() => current;
}

class _SignedOut extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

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

class _General extends GeneralSettingsNotifier {
  @override
  GeneralSettings build() =>
      const GeneralSettings(autoSelectStreamSource: true);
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

Widget _drawer(BuildContext context, WidgetRef ref) => AppSideMenuShell(
  currentBranchIndex: TaskbarDestination.home.branchIndex,
  entries: phoneFixedSideMenuEntries(
    context,
    ref,
    currentBranchIndex: TaskbarDestination.home.branchIndex,
    onDestination: (_) => throw StateError('Catalog must not switch tabs'),
  ),
  destinations: const [],
  onDestination: (_) => throw StateError('Catalog must not switch tabs'),
  onAccount: () => throw StateError('No account in this fixture'),
  canOpen: () => true,
  canPopWhenClosed: false,
  onBackWhenClosed: () {},
  child: const Scaffold(body: Center(child: AppSideMenuButton())),
);

typedef _App = ({
  ProviderContainer state,
  _CatalogFake foreign,
  List<DetailsRouteExtra> details,
  List<String> prohibited,
});

Future<_App> _open(
  WidgetTester tester,
  _CatalogFake native, {
  bool wide = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = wide
      ? const Size(1280, 800)
      : const Size(390, 740);
  addTearDown(tester.view.reset);
  final prohibited = <String>[];
  Never forbid(String name) {
    prohibited.add(name);
    throw StateError('Unexpected fixture dependency: $name');
  }

  final foreign = _CatalogFake(
    'external-fixture',
    (_) => forbid('external catalog'),
  );
  final details = <DetailsRouteExtra>[];
  final testState = ProviderContainer(
    overrides: [
      animeWitcherAccountControllerProvider.overrideWith(_SignedOut.new),
      animeWitcherAccountServiceProvider.overrideWith(
        (_) => forbid('account service'),
      ),
      anime3rbAccountServiceProvider.overrideWith((ref) {
        final fixture = _NoAnime3rb();
        ref.onDispose(fixture.dispose);
        return fixture;
      }),
      witanimeAccountServiceProvider.overrideWith((ref) {
        final fixture = _NoWitanime();
        ref.onDispose(fixture.dispose);
        return fixture;
      }),
      storageServiceProvider.overrideWith((_) => forbid('storage')),
      secureTokenStorageProvider.overrideWith((_) => forbid('token storage')),
      dioClientProvider.overrideWith((_) => forbid('transport')),
      extensionManagerProvider.overrideWith(() => _Registry([foreign, native])),
      activeProviderProvider.overrideWith(() => _Active(foreign)),
      generalSettingsProvider.overrideWith(_General.new),
      appThemeStyleProvider.overrideWith(_Theme.new),
      seasonsBarStyleProvider.overrideWith(_Seasons.new),
      appLayoutStyleProvider.overrideWith(_Layout.new),
    ],
  );
  addTearDown(testState.dispose);
  testState.read(searchDomainProvider.notifier).set(SearchDomain.manga);
  testState.read(searchQueryProvider.notifier).set('بحث محفوظ في تبويب البحث');
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => wide
            ? const MoreScreen()
            : Consumer(builder: (context, ref, _) => _drawer(context, ref)),
      ),
      GoRoute(
        path: '/details',
        builder: (_, route) {
          final extra = route.extra! as DetailsRouteExtra;
          if (!details.contains(extra)) details.add(extra);
          return const Scaffold(body: Text('صفحة تفاصيل الاختبار'));
        },
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: testState,
      child: MaterialApp.router(
        routerConfig: router,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (
    state: testState,
    foreign: foreign,
    details: details,
    prohibited: prohibited,
  );
}

Finder _card(String title) => find.byWidgetPredicate(
  (widget) => widget is MultimediaCard && widget.title == title,
  description: 'catalog card $title',
);

ProviderMediaPage _catalogPage() =>
    ProviderMediaPage(items: _results, nextOffset: 30, hasMore: false);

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
  });

  testWidgets(
    'phone drawer omits alphabetical anime catalog and pushed catalog renders three across',
    (tester) async {
      final native = _CatalogFake(
        animeWitcherNativeProviderId,
        (_) => _catalogPage(),
      );
      final app = await _open(tester, native);
      await tester.tap(find.byKey(const ValueKey('app-side-menu-button')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          const ValueKey('app-side-menu-page-alphabetical-anime-catalog'),
        ),
        findsNothing,
      );
      expect(find.text('قائمة الأنمي'), findsNothing);
      final nav = Navigator.of(
        tester.element(find.byType(AppSideMenuShell)),
        rootNavigator: true,
      );
      unawaited(
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => const AlphabeticalAnimeCatalog(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlphabeticalAnimeCatalog), findsOneWidget);
      expect(find.byType(AppBackButton), findsOneWidget);
      final req = native.requests.single;
      expect(
        (req.query, req.sort, req.offset, req.limit),
        ('', 'name_asc', 0, 30),
      );
      expect(app.foreign.requests, isEmpty);
      final a = tester.getTopRight(_card(_first));
      final b = tester.getTopRight(_card(_second));
      final c = tester.getTopRight(_card(_third));
      final d = tester.getTopRight(_card(_fourth));
      expect(a.dy, moreOrLessEquals(b.dy));
      expect(b.dy, moreOrLessEquals(c.dy));
      expect(d.dy, greaterThan(c.dy));
      expect(a.dx, greaterThan(b.dx));
      expect(b.dx, greaterThan(c.dx));
      await tester.tap(_card(_second));
      await tester.pumpAndSettle();
      expect(find.text('صفحة تفاصيل الاختبار'), findsOneWidget);
      expect(app.details.single.item, same(_results[1]));
      expect(app.details.single.autoPlay, isFalse);
      expect(app.state.read(searchDomainProvider), SearchDomain.manga);
      expect(app.state.read(searchQueryProvider), 'بحث محفوظ في تبويب البحث');
      expect(app.prohibited, isEmpty);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'wide More opens an embedded alphabetical pane, retries and routes the exact card',
    (tester) async {
      var attempts = 0;
      final native = _CatalogFake(animeWitcherNativeProviderId, (_) {
        if (attempts++ == 0) throw StateError('inert first page rejection');
        return _catalogPage();
      });
      final app = await _open(tester, native, wide: true);
      await tester.tap(find.text('قائمة الأنمي'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(MorePaneScope),
          matching: find.byType(AlphabeticalAnimeCatalog),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(AlphabeticalAnimeCatalog),
          matching: find.byType(AppBackButton),
        ),
        findsNothing,
      );
      expect(find.text('تعذر تحميل النتائج.'), findsOneWidget);
      await tester.tap(find.text('إعادة المحاولة'));
      await tester.pumpAndSettle();
      expect(native.requests.map((req) => (req.offset, req.sort)), [
        (0, 'name_asc'),
        (0, 'name_asc'),
      ]);
      await tester.tap(_card(_fourth));
      await tester.pumpAndSettle();
      expect(find.text('صفحة تفاصيل الاختبار'), findsOneWidget);
      expect(app.details.single.item, same(_results.last));
      expect(app.foreign.requests, isEmpty);
      expect(app.prohibited, isEmpty);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
}
