import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/home/presentation/home_state.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_section.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/news/presentation/news_list_screen.dart';
import 'package:animewitcher/features/news/presentation/open_news.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_navigation_bars.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
// Match the existing Material frontend.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../../support/memory_storage_service.dart';
import '../../../home/presentation/discovery/phone_render.dart';

const _lead = NewsItem(id: '1', title: 'المقدمة', imageUrl: '');
const _extra = NewsItem(id: '2', title: 'الخبر التالي', imageUrl: '');

final class _Feed extends AnimeWitcherProvider {
  final reads = <(int, int)>[];
  final gate = Completer<ProviderNewsPage>();
  @override
  String get packageName => 'offline.fixture';
  @override
  String get name => 'Fixture';
  @override
  String get version => '1';
  @override
  String get mainUrl => 'https://fixture.invalid';
  @override
  Set<ProviderType> get supportedTypes => const {ProviderType.anime};
  @override
  List<String> get languages => const ['ar'];
  @override
  Future<ProviderNewsPage> getNewsPage({int offset = 0, int limit = 20}) {
    reads.add((offset, limit));
    return gate.future;
  }

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => const {};
  @override
  Future<MultimediaItem> getDetails(String url) async =>
      throw StateError('Unexpected details');
  @override
  Future<List<StreamResult>> loadStreams(String url) async => const [];
  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async => const [];
}

final class _Offline extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

final class _NoHistory extends ContinueWatchingNotifier {
  @override
  List<HistoryItem> build() => const [];
  @override
  Future<void> refreshFromServer() async {}
}

final class _Catalogue extends HomeData {
  @override
  HomeState build() =>
      const HomeSuccess({'Trending': <MultimediaItem>[]}, news: [_lead]);
}

Future<void> _themeChange(WidgetTester t, {required bool home}) async {
  final original = debugDefaultTargetPlatformOverride;
  final fallback = artworkFallbackEnabled.value;
  final interval = VisibilityDetectorController.instance.updateInterval;
  debugDefaultTargetPlatformOverride = home
      ? TargetPlatform.iOS
      : TargetPlatform.android;
  VisibilityDetectorController.instance.updateInterval = Duration.zero;
  artworkFallbackEnabled.value = false;
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = home ? const Size(390, 844) : const Size(1240, 860);
  addTearDown(() {
    t.view.reset();
    debugDefaultTargetPlatformOverride = original;
    artworkFallbackEnabled.value = fallback;
    VisibilityDetectorController.instance.updateInterval = interval;
  });
  await useDiscoveryFonts(t);
  final feed = _Feed();
  final container = ProviderContainer(
    overrides: [
      storageServiceProvider.overrideWithValue(MemoryStorageService()),
      extensionManagerProvider.overrideWithValue([feed]),
      activeProviderProvider.overrideWithValue(feed),
      animeWitcherAccountControllerProvider.overrideWith(_Offline.new),
      continueWatchingProvider.overrideWith(_NoHistory.new),
      homeDataProvider.overrideWith(_Catalogue.new),
      deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      mangaHasOwnTabProvider.overrideWithValue(false),
    ],
  );
  addTearDown(container.dispose);
  Widget app(bool dark) => UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      theme: dark ? ThemeData.dark() : ThemeData.light(),
      locale: const Locale('ar'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: home
          ? const HomeScreen()
          : Scaffold(
              body: Consumer(
                builder: (context, ref, _) => AppSideRail(
                  destinations: const [],
                  currentBranchIndex: 0,
                  onTap: (_) {},
                  onNews: () => openNewsScreen(context, ref),
                  onAccount: () {},
                ),
              ),
            ),
    ),
  );
  await t.pumpWidget(app(false));
  await t.pumpAndSettle();
  final opener = home
      ? find.descendant(
          of: find.byType(NewsSection),
          matching: find.text('عرض الكل'),
        )
      : find.descendant(
          of: find.byType(AppSideRail),
          matching: find.byIcon(Icons.newspaper_rounded),
        );
  await t.tap(opener.hitTestable());
  await t.pumpAndSettle();
  final route = find.byType(NewsListScreen);
  final before = t.widget<NewsListScreen>(route);
  expect(feed.reads, isEmpty);
  expect(before.initialItems, const [_lead]);
  await t.tap(
    find
        .descendant(of: route, matching: find.text('تحميل المزيد'))
        .hitTestable(),
  );
  await t.pump();
  expect(feed.reads, [(0, 20)]);
  final instance = t.state(route);
  await t.pumpWidget(app(true));
  await t.pump(const Duration(milliseconds: 350));
  final after = t.widget<NewsListScreen>(route);
  expect(t.state(route), same(instance));
  expect(Theme.of(t.element(route)).brightness, Brightness.dark);
  feed.gate.complete(
    const ProviderNewsPage(items: [_extra], nextOffset: 10, hasMore: false),
  );
  await t.pumpAndSettle();
  expect(feed.reads, [(0, 20)]);
  expect(find.text(_extra.title), findsOneWidget);
  expect(after.loadPage, same(before.loadPage));
  expect(t.takeException(), isNull);
  await t.pumpWidget(const SizedBox.shrink());
}

void main() {
  testWidgets(
    'News entry: Changing appearance while loading Home news keeps the pending preview extension',
    (t) => _themeChange(t, home: true),
  );
  testWidgets(
    'News entry: A side-rail News request still belongs to its original provider after theme change',
    (t) => _themeChange(t, home: false),
  );
}
