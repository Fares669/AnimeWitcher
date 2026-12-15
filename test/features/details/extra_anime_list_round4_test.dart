import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/item_provider_resolution.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_provider.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/details/presentation/extra_anime_list_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

const _parentUrl = 'catalogue-fixture://title';
const _childUrl = 'catalogue-fixture://child';
const _routeName = 'complete-catalogue-details-fixture';
const _providerId = 'known.provider';

MultimediaItem _item(
  String title, {
  String url = _childUrl,
  String? provider,
  String? relation,
  Map<String, String>? sync,
}) => MultimediaItem(
  title: title,
  url: url,
  provider: provider,
  posterUrl: '',
  relationLabel: relation,
  syncData: sync,
  contentType: MultimediaContentType.anime,
);

class _Provider extends AnimeWitcherNativeProvider {
  _Provider(this.rows) : super(Dio(), SettingsRepository(StorageService()));
  final List<MultimediaItem> rows;
  final queries = <(String, String, bool)>[];
  Object? failure;

  @override
  String get packageName => _providerId;

  @override
  Future<RelatedAnimePage> getRelatedPage(
    String url, {
    bool includeAll = false,
  }) async {
    queries.add(('related', url, includeAll));
    if (failure case final error?) throw error;
    return RelatedAnimePage(items: rows);
  }

  @override
  Future<SimilarAnimePage> getRecommendationsPage(
    String url, {
    bool includeAll = false,
  }) async {
    queries.add(('similar', url, includeAll));
    if (failure case final error?) throw error;
    return SimilarAnimePage(items: rows);
  }
}

class _RouteProbe extends NavigatorObserver {
  final opens = <DetailsRouteExtra>[];
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route.settings.name == _routeName) {
      opens.add(route.settings.arguments! as DetailsRouteExtra);
    }
  }
}

typedef _Ready = ({_Provider provider, GoRouter router, _RouteProbe observer});

Future<_Ready> _mount(
  WidgetTester t,
  List<MultimediaItem> rows, {
  String? provider = _providerId,
  bool similar = false,
  double scale = 1,
}) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final fallback = artworkFallbackEnabled.value;
  artworkFallbackEnabled.value = false;
  addTearDown(() => artworkFallbackEnabled.value = fallback);
  final source = _item('العمل الأصلي', provider: provider, url: _parentUrl);
  final catalogue = _Provider(rows);
  final observer = _RouteProbe();
  final router = GoRouter(
    observers: [observer],
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => similar
            ? SimilarAnimeScreen(source: source)
            : RelatedAnimeScreen(source: source),
      ),
      GoRoute(
        path: '/details',
        pageBuilder: (_, state) => MaterialPage<void>(
          key: state.pageKey,
          name: _routeName,
          arguments: state.extra as DetailsRouteExtra,
          child: const Scaffold(body: Center(child: Text('صفحة العمل المحدد'))),
        ),
      ),
    ],
  );
  addTearDown(router.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [itemSourceProvider(provider).overrideWithValue(catalogue)],
      child: MaterialApp.router(
        routerConfig: router,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(platform: TargetPlatform.iOS),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  return (provider: catalogue, router: router, observer: observer);
}

Finder _card(String title) => find.byWidgetPredicate(
  (widget) => widget is MultimediaCard && widget.title == title,
);

Future<void> _open(WidgetTester t, String label) async {
  expect(_card(label).hitTestable(), findsOneWidget);
  await t.tap(_card(label).hitTestable());
  await t.pumpAndSettle();
  expect(find.text('صفحة العمل المحدد').hitTestable(), findsOneWidget);
}

void main() {
  testWidgets(
    'C503 repeated canonical related titles use one card and preserve the first catalogue credit',
    (t) async {
      final h = await _mount(t, [
        _item('العنوان الأول', relation: 'موسم سابق'),
        _item('العنوان المكرر', url: '  $_childUrl ', provider: _providerId),
      ]);
      expect(h.provider.queries, [('related', _parentUrl, true)]);
      expect(_card('العنوان الأول'), findsOneWidget);
      expect(_card('العنوان المكرر'), findsNothing);
      expect(find.text('موسم سابق'), findsOneWidget);
    },
  );

  testWidgets(
    'C504 a shared URL is still distinct across explicitly different catalogues',
    (t) async {
      final h = await _mount(t, [
        _item('عمل من المصدر الأول', provider: 'one'),
        _item('عمل من المصدر الثاني', provider: 'two'),
      ]);
      expect(_card('عمل من المصدر الأول'), findsOneWidget);
      await _open(t, 'عمل من المصدر الثاني');
      expect(h.observer.opens.single.item.provider, 'two');
    },
  );

  testWidgets(
    'C505 related lists exclude their own exact title without hiding a distinct catalogue work',
    (t) async {
      await _mount(t, [
        _item('نسخة من العمل الأصلي', url: _parentUrl),
        _item('عمل آخر من مزوّد مختلف', url: _parentUrl, provider: 'another'),
      ]);
      expect(_card('نسخة من العمل الأصلي'), findsNothing);
      expect(_card('عمل آخر من مزوّد مختلف'), findsOneWidget);
    },
  );

  testWidgets(
    'C506 unavailable URL records never create a dead all-similar title route',
    (t) async {
      final h = await _mount(t, [
        _item('نتيجة بسجل ناقص', url: '  '),
        _item('نتيجة قابلة للفتح'),
      ], similar: true);
      expect(h.provider.queries, [('similar', _parentUrl, true)]);
      expect(_card('نتيجة بسجل ناقص'), findsNothing);
      await _open(t, 'نتيجة قابلة للفتح');
      expect(h.observer.opens.single.item.url, _childUrl);
    },
  );

  testWidgets(
    'C507 a child without an explicit provider receives the provider which loaded it',
    (t) async {
      final h = await _mount(t, [_item('نتيجة تابعة للمزوّد')], provider: null);
      await _open(t, 'نتيجة تابعة للمزوّد');
      expect(h.observer.opens.single.item.provider, _providerId);
    },
  );

  testWidgets(
    'C508 canonical title route trims provider and URL without losing visible content',
    (t) async {
      final h = await _mount(t, [
        _item(
          'عنوان بمسافات',
          url: '  $_childUrl ',
          provider: ' fallback.web  ',
        ),
      ]);
      await _open(t, 'عنوان بمسافات');
      expect(h.observer.opens.single.item.provider, 'fallback.web');
      expect(h.observer.opens.single.item.url, _childUrl);
      expect(h.observer.opens.single.item.title, 'عنوان بمسافات');
    },
  );

  testWidgets(
    'C509 opening a Witanime result uses the shared typed resume position',
    (t) async {
      const episode = 'https://witanime.site/watch/new/7';
      final link = WitanimeProvider.parseCatalogLink(episode)!;
      final h = await _mount(t, [
        _item(
          'مواصلة من ذات صلة',
          provider: WitanimeProvider.id,
          url: link.work.toString(),
          sync: {WitanimeProvider.watchUrlKey: episode},
        ),
      ]);
      await _open(t, 'مواصلة من ذات صلة');
      expect(h.observer.opens.single.resumeEpisodeUrl, episode);
    },
  );

  testWidgets(
    'C510 explicit external provider data is not overwritten by the related list provider',
    (t) async {
      final foreign = _item('عمل خارجي', provider: Anime3rbProvider.id);
      final h = await _mount(t, [foreign]);
      await _open(t, 'عمل خارجي');
      expect(h.observer.opens.single.item, same(foreign));
    },
  );

  testWidgets(
    'C511 an Anime3rb resume link belonging to another work stays rejected',
    (t) async {
      final h = await _mount(t, [
        _item(
          'عنوان مطابق للكتالوج',
          provider: Anime3rbProvider.id,
          url: 'https://anime3rb.com/titles/other',
          sync: {
            Anime3rbProvider.watchUrlKey:
                'https://anime3rb.com/episode/bleach/12',
          },
        ),
      ], similar: true);
      await _open(t, 'عنوان مطابق للكتالوج');
      expect(h.observer.opens.single.resumeEpisodeUrl, isNull);
    },
  );

  testWidgets(
    'C512 two same-frame card activations do not stack duplicate details routes',
    (t) async {
      final h = await _mount(t, [_item('نتيجة واحدة')]);
      final card = _card('نتيجة واحدة').hitTestable();
      await t.tap(card);
      await t.tap(card);
      await t.pumpAndSettle();
      expect(h.observer.opens, hasLength(1));
      h.router.pop();
      await t.pumpAndSettle();
      expect(card, findsOneWidget);
    },
  );

  testWidgets(
    'C513 returning from a full-list card can open a different canonical item',
    (t) async {
      final h = await _mount(t, [
        _item('الأولى'),
        _item('الثانية', url: 'fixture://second'),
      ]);
      await _open(t, 'الأولى');
      h.router.pop();
      await t.pumpAndSettle();
      await _open(t, 'الثانية');
      expect(h.observer.opens.map((route) => route.item.url), [
        _childUrl,
        'fixture://second',
      ]);
    },
  );

  testWidgets(
    'C514 the long real full-list grid builds only visible rows and can open the tail',
    (t) async {
      final h = await _mount(t, [
        for (var i = 0; i < 140; i++)
          _item('نتيجة $i', url: 'fixture://item/$i'),
      ], similar: true);
      expect(find.byType(MultimediaCard).evaluate().length, lessThan(35));
      final last = _card('نتيجة 139');
      await t.scrollUntilVisible(last, 500, maxScrolls: 50);
      await t.pumpAndSettle();
      await _open(t, 'نتيجة 139');
      expect(h.observer.opens.single.item.url, 'fixture://item/139');
    },
  );

  testWidgets(
    'C515 failed full-list refresh at 200 percent does not clip the retry action',
    (t) async {
      final h = await _mount(t, [_item('العنوان الباقي')], scale: 2);
      h.provider.failure = StateError('fixture connection failed');
      await t
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await t.pumpAndSettle();
      expect(_card('العنوان الباقي'), findsOneWidget);
      final retry = find.byTooltip('إعادة محاولة تحديث النتائج');
      expect(retry.hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
      h.provider.failure = null;
      await t.tap(retry);
      await t.pumpAndSettle();
      expect(retry, findsNothing);
      expect(h.provider.queries, hasLength(3));
    },
  );
}
