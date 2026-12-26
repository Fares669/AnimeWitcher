import 'dart:async';

import 'package:animewitcher/core/widgets/m3_feedback_pill.dart';
import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';
import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/navigation/app_layout_style.dart';
import 'package:animewitcher/core/navigation/taskbar_destination.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/home/presentation/home_sections_provider.dart';
import 'package:animewitcher/features/home/presentation/home_state.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_hero_carousel.dart';
import 'package:animewitcher/features/home/presentation/widgets/media_horizontal_list.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/onboarding/first_run_setup_screen.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_scaffold.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../support/memory_storage_service.dart';

class _Storage extends MemoryStorageService {
  @override
  String? getString(String key) =>
      key == FirstRunSetup.storageKey ? 'done' : null;
}

class _HomeData extends HomeData {
  int calls = 0;
  final keepCurrentValues = <bool>[];
  Completer<void>? pending;

  String showTitle = 'Show';

  @override
  HomeState build() => HomeSuccess({
    'Trending': [
      MultimediaItem(title: '$showTitle feature', url: 'hero', posterUrl: ''),
    ],
    for (var i = 0; i < 10; i++)
      'Section $i': [
        MultimediaItem(title: '$showTitle $i', url: 'show-$i', posterUrl: ''),
      ],
  });

  @override
  Future<void> fetch({bool keepCurrent = false}) async {
    calls++;
    keepCurrentValues.add(keepCurrent);
    await pending?.future;
  }

  void showLoading() => state = const HomeLoading();

  void showSuccess() => state = build();
}

class _ContinueWatching extends ContinueWatchingNotifier {
  _ContinueWatching({this.resumeFixture = false});

  final bool resumeFixture;
  int calls = 0;
  Completer<void>? pending;

  @override
  List<HistoryItem> build() => resumeFixture ? [_entry(10)] : [];

  void publishPosition(int position) {
    state = [_entry(position)];
  }

  void removeResumeEntry() => state = const [];

  HistoryItem _entry(int position) => HistoryItem(
    item: MultimediaItem(title: 'Resume show', url: 'resume', posterUrl: ''),
    position: position,
    duration: 100,
    timestamp: position,
  );

  @override
  Future<void> refreshFromServer() async {
    calls++;
    await pending?.future;
  }
}

class _Settings extends GeneralSettingsNotifier {
  @override
  GeneralSettings build() => const GeneralSettings();
}

class _Account extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

void main() {
  setUp(() {
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
  });

  testWidgets('resume-only changes stay inside the real Home shelf', (
    tester,
  ) async {
    final (:data, :history, :scroll) = await _pumpHome(
      tester,
      layout: AppLayoutStyle.sideRail,
      resumeFixture: true,
    );
    scroll.jumpTo(220);
    await tester.pumpAndSettle();

    final progressFinder = find.byType(LinearProgressIndicator);
    double? progress() =>
        tester.widget<LinearProgressIndicator>(progressFinder).value;
    final heroFinder = find.byType(HomeHeroCarousel);
    final rails = find.byType(MediaHorizontalList);
    final hero = tester.widget(heroFinder);
    final firstRail = tester.widget(rails.first);
    for (final position in [11, 16, 22]) {
      history.publishPosition(position);
      await tester.pump();
      expect(progress(), closeTo(position / 100, 0.0001));
      expect(tester.widget(heroFinder), same(hero));
      expect(tester.widget(rails.first), same(firstRail));
    }
    expect(scroll.offset, 220);
    expect(data.calls, 0);
    expect(history.calls, 0);

    await tester.tap(find.byIcon(TaskbarDestination.search.icon).hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('Search page'), findsOneWidget);
    history.publishPosition(34);
    await tester.pump();
    await tester.tap(find.byIcon(TaskbarDestination.home.icon).hitTestable());
    await tester.pumpAndSettle();
    expect(progress(), closeTo(0.34, 0.0001));
    expect(scroll.offset, 220);
    expect(data.calls, 0);
    expect(history.calls, 0);

    // Player and details routes can also cover Home instead of switching tabs.
    final navigator = Navigator.of(tester.element(heroFinder));
    unawaited(
      navigator.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Over Home')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Over Home'), findsOneWidget);
    history.publishPosition(50);
    await tester.pump();
    navigator.pop();
    await tester.pumpAndSettle();
    expect(progress(), closeTo(0.50, 0.0001));
    expect(scroll.offset, 220);

    final refresh = tester.widget<RefreshIndicator>(
      find.byType(RefreshIndicator),
    );
    await refresh.onRefresh();
    await tester.pumpAndSettle();
    expect(data.calls, 1);
    expect(history.calls, 1);
    expect(data.keepCurrentValues, [true]);

    // Real catalogue changes remain independent and rebuild the carousel/rails.
    final heroBeforeCatalogueChange = tester.widget(heroFinder);
    data.showTitle = 'Updated show';
    data.showSuccess();
    await tester.pumpAndSettle();
    expect(tester.widget(heroFinder), isNot(same(heroBeforeCatalogueChange)));
    expect(
      tester.widget<MediaHorizontalList>(rails.first).mediaList.first.title,
      'Updated show 0',
    );
    expect(progress(), closeTo(0.50, 0.0001));

    // Preserve the empty shelf behavior and reinsert it with current progress.
    history.removeResumeEntry();
    await tester.pumpAndSettle();
    expect(progressFinder, findsNothing);
    history.publishPosition(75);
    await tester.pumpAndSettle();
    expect(progress(), closeTo(0.75, 0.0001));
    await _disposeHome(tester);
  });

  for (final layout in <AppLayoutStyle?>[...AppLayoutStyle.values, null]) {
    testWidgets(
      '${layout?.name ?? 'phone dock'}: reselecting Home animates up and shows pull refresh',
      (tester) async {
        final (:data, :history, :scroll) = await _pumpHome(
          tester,
          layout: layout,
        );
        final homeState = tester.state(find.byType(HomeScreen));
        scroll.jumpTo(500);
        await tester.pumpAndSettle();
        expect(scroll.offset, 500);
        data.pending = Completer<void>();
        history.pending = Completer<void>();

        await tester.tap(
          find.byIcon(TaskbarDestination.home.selectedIcon).hitTestable(),
        );
        await tester.pump();
        expect(scroll.offset, 500);
        await tester.pump(const Duration(milliseconds: 100));
        expect(scroll.offset, allOf(greaterThan(0), lessThan(500)));
        // Repeated taps during the scroll must not restart it or queue refreshes.
        await tester.tap(
          find.byIcon(TaskbarDestination.home.selectedIcon).hitTestable(),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(scroll.offset, 0);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump(const Duration(milliseconds: 200));
        expect(data.calls, 1);
        expect(history.calls, 1);
        expect(data.keepCurrentValues, [true]);
        expect(tester.state(find.byType(HomeScreen)), same(homeState));
        final indicator = tester.state(find.byType(RefreshIndicator));
        expect(find.byType(RefreshProgressIndicator), findsOneWidget);
        expect(
          tester
              .widget<RefreshProgressIndicator>(
                find.byType(RefreshProgressIndicator),
              )
              .value,
          isNull,
        );

        // A second tap and pull-refresh during the same request share its work.
        await tester.tap(
          find.byIcon(TaskbarDestination.home.selectedIcon).hitTestable(),
        );
        final refresh = tester.widget<RefreshIndicator>(
          find.byType(RefreshIndicator),
        );
        final overlappingPull = refresh.onRefresh();
        await tester.pump();
        expect(data.calls, 1);
        expect(history.calls, 1);
        expect(tester.state(find.byType(RefreshIndicator)), same(indicator));
        data.pending!.complete();
        history.pending!.complete();
        await overlappingPull;
        await tester.pumpAndSettle();

        // A new actual pull uses the same refresh operations and lock.
        data.pending = Completer<void>();
        history.pending = Completer<void>();
        await tester.drag(find.byType(CustomScrollView), const Offset(0, 400));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expect(data.calls, 2);
        expect(history.calls, 2);
        expect(tester.state(find.byType(RefreshIndicator)), same(indicator));
        expect(find.byType(RefreshProgressIndicator), findsOneWidget);
        await tester.tap(
          find.byIcon(TaskbarDestination.home.selectedIcon).hitTestable(),
        );
        expect(data.calls, 2);
        expect(history.calls, 2);
        data.pending!.complete();
        history.pending!.complete();
        await tester.pumpAndSettle();

        // Selecting Home from another tab preserves the existing Home position.
        scroll.jumpTo(350);
        await tester.tap(
          find.byIcon(TaskbarDestination.search.icon).hitTestable(),
        );
        await tester.pumpAndSettle();
        expect(find.text('Search page'), findsOneWidget);
        await tester.tap(
          find.byIcon(TaskbarDestination.home.icon).hitTestable(),
        );
        await tester.pumpAndSettle();
        expect(tester.state(find.byType(HomeScreen)), same(homeState));
        expect(scroll.offset, 350);
        expect(data.calls, 2);
        expect(history.calls, 2);

        // A failed pull releases the shared lock, so Home can refresh again.
        data.pending = Completer<void>();
        history.pending = Completer<void>();
        final failedPull = refresh.onRefresh();
        data.pending!.completeError(StateError('offline'));
        history.pending!.complete();
        await failedPull;
        await tester.pump();
        final failure = find.text('Unable to refresh. Try again.');
        expect(failure, findsOneWidget);
        // The global failure pill must never take the Home tap below it.
        final homeTab = find.byIcon(TaskbarDestination.home.selectedIcon);
        expect(homeTab.hitTestable(), findsOneWidget);
        if (layout == null) {
          final pill = find.ancestor(
            of: failure,
            matching: find.byType(M3FeedbackPill),
          );
          expect(
            tester.getBottomLeft(pill).dy,
            lessThan(tester.getTopLeft(homeTab).dy),
          );
        }
        expect(data.calls, 3);
        data.pending = Completer<void>();
        history.pending = Completer<void>();
        await tester.tap(
          find.byIcon(TaskbarDestination.home.selectedIcon).hitTestable(),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump(const Duration(milliseconds: 200));
        expect(scroll.offset, 0);
        expect(data.calls, 4);
        expect(history.calls, 4);
        data.pending!.complete();
        history.pending!.complete();
        await tester.pumpAndSettle();
        // Tab taps have no caller awaiting the refresh: network failures must
        // still be handled, and a later tap must be able to retry.
        data.pending = Completer<void>();
        history.pending = Completer<void>();
        await tester.tap(
          find.byIcon(TaskbarDestination.home.selectedIcon).hitTestable(),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        data.pending!.complete();
        history.pending!.completeError(StateError('offline sync'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        data.pending = null;
        history.pending = null;
        await tester.tap(
          find.byIcon(TaskbarDestination.home.selectedIcon).hitTestable(),
        );
        await tester.pumpAndSettle();
        expect(data.calls, 6);
        expect(history.calls, 6);
        await _disposeHome(tester);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets('reduced motion skips the scroll animation', (tester) async {
    final (:data, :history, :scroll) = await _pumpHome(
      tester,
      disableAnimations: true,
    );
    scroll.jumpTo(500);
    await tester.pumpAndSettle();
    data.pending = Completer<void>();
    history.pending = Completer<void>();

    await _tapHome(tester);
    await tester.pump();
    expect(scroll.offset, 0);
    await tester.pump(const Duration(milliseconds: 200));
    expect(data.calls, 1);
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);
    data.pending!.complete();
    history.pending!.complete();
    await tester.pumpAndSettle();
    await _disposeHome(tester);
  });

  testWidgets('disposal during the scroll does not start a refresh', (
    tester,
  ) async {
    final (:data, :history, :scroll) = await _pumpHome(tester);
    scroll.jumpTo(500);
    await tester.pumpAndSettle();
    await _tapHome(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(scroll.offset, allOf(greaterThan(0), lessThan(500)));

    await _disposeHome(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(data.calls, 0);
    expect(history.calls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a refresh failure after disposal is safe', (tester) async {
    final (:data, :history, scroll: _) = await _pumpHome(tester);
    data.pending = Completer<void>();
    history.pending = Completer<void>();
    await _tapHome(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(data.calls, 1);
    expect(history.calls, 1);

    await _disposeHome(tester);
    data.pending!.completeError(StateError('offline'));
    history.pending!.completeError(StateError('offline sync'));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed manual pull dismisses the indicator and allows retry', (
    tester,
  ) async {
    final (:data, :history, scroll: _) = await _pumpHome(tester);
    data.pending = Completer<void>();
    history.pending = Completer<void>();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 400));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(data.calls, 1);
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);

    data.pending!.completeError(StateError('offline'));
    history.pending!.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(RefreshProgressIndicator), findsNothing);
    expect(find.text('Unable to refresh. Try again.'), findsOneWidget);
    expect(
      find.byIcon(TaskbarDestination.home.selectedIcon).hitTestable(),
      findsOneWidget,
    );
    data.pending = Completer<void>();
    history.pending = Completer<void>();
    await _tapHome(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(data.calls, 2);
    expect(history.calls, 2);
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);
    data.pending!.complete();
    history.pending!.complete();
    await tester.pumpAndSettle();
    await _disposeHome(tester);
  });

  testWidgets('a mouse pull uses the externally keyed indicator', (
    tester,
  ) async {
    final (:data, :history, scroll: _) = await _pumpHome(tester);
    data.pending = Completer<void>();
    history.pending = Completer<void>();
    final start =
        tester.getTopLeft(find.byType(CustomScrollView)) +
        const Offset(200, 100);
    final gesture = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, 100));
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(data.calls, 1);
    expect(history.calls, 1);
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);
    await _tapHome(tester);
    await tester.pump(const Duration(milliseconds: 200));
    expect(data.calls, 1);
    expect(history.calls, 1);
    data.pending!.complete();
    history.pending!.complete();
    await tester.pumpAndSettle();
    await _disposeHome(tester);
  });
  testWidgets('a manual scroll can interrupt the return-to-top animation', (
    tester,
  ) async {
    final (:data, :history, :scroll) = await _pumpHome(tester);
    scroll.jumpTo(500);
    await tester.pumpAndSettle();
    data.pending = Completer<void>();
    history.pending = Completer<void>();
    await _tapHome(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -150));
    await _pumpRefreshAnimations(tester);
    expect(scroll.offset, greaterThan(0));
    expect(data.calls, 1);
    expect(history.calls, 1);
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);
    data.pending!.complete();
    history.pending!.complete();
    await tester.pumpAndSettle();
    await _disposeHome(tester);
  });

  testWidgets('a refresh completed on Search can be reselected visibly', (
    tester,
  ) async {
    final (:data, :history, scroll: _) = await _pumpHome(tester);
    data.pending = Completer<void>();
    history.pending = Completer<void>();
    await _tapHome(tester);
    await _pumpRefreshAnimations(tester);
    expect(data.calls, 1);
    await tester.tap(find.byIcon(TaskbarDestination.search.icon).hitTestable());
    await tester.pumpAndSettle();
    data.pending!.complete();
    history.pending!.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    data.pending = Completer<void>();
    history.pending = Completer<void>();
    await tester.tap(find.byIcon(TaskbarDestination.home.icon).hitTestable());
    await tester.pump();
    await _tapHome(tester);
    await _pumpRefreshAnimations(tester);
    expect(data.calls, 2);
    expect(history.calls, 2);
    final spinner = find.byType(RefreshProgressIndicator);
    expect(spinner, findsOneWidget);
    final scale = tester.widget<ScaleTransition>(
      find.ancestor(of: spinner, matching: find.byType(ScaleTransition)).first,
    );
    expect(scale.scale.value, greaterThan(0.9));
    data.pending!.complete();
    history.pending!.complete();
    await tester.pumpAndSettle();
    await _disposeHome(tester);
  });

  testWidgets('replacing the indicator does not leave Home reselect locked', (
    tester,
  ) async {
    final (:data, :history, scroll: _) = await _pumpHome(tester);
    data.pending = Completer<void>();
    history.pending = Completer<void>();
    await _tapHome(tester);
    await _pumpRefreshAnimations(tester);
    expect(data.calls, 1);

    data.showLoading();
    await tester.pump();
    data.pending!.complete();
    history.pending!.complete();
    await tester.pump();
    data.showSuccess();
    await tester.pumpAndSettle();
    data.pending = Completer<void>();
    history.pending = Completer<void>();
    await _tapHome(tester);
    await _pumpRefreshAnimations(tester);
    expect(data.calls, 2);
    expect(history.calls, 2);
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);
    data.pending!.complete();
    history.pending!.complete();
    await tester.pumpAndSettle();
    await _disposeHome(tester);
  });

  for (final manualPull in [false, true]) {
    testWidgets(
      'Home tapped during ${manualPull ? 'manual pull' : 'tab refresh'} dismissal keeps its next spinner visible',
      (tester) async {
        final (:data, :history, scroll: _) = await _pumpHome(tester);
        data.pending = Completer<void>();
        history.pending = Completer<void>();
        if (manualPull) {
          await tester.drag(
            find.byType(CustomScrollView),
            const Offset(0, 400),
          );
        } else {
          await _tapHome(tester);
        }
        await _pumpRefreshAnimations(tester);
        expect(data.calls, 1);
        data.pending!.complete();
        history.pending!.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        data.pending = Completer<void>();
        history.pending = Completer<void>();
        await _tapHome(tester);
        await _pumpRefreshAnimations(tester);
        expect(data.calls, 2);
        expect(history.calls, 2);
        final spinner = find.byType(RefreshProgressIndicator);
        expect(spinner, findsOneWidget);
        final scale = tester.widget<ScaleTransition>(
          find
              .ancestor(of: spinner, matching: find.byType(ScaleTransition))
              .first,
        );
        expect(scale.scale.value, greaterThan(0.9));
        data.pending!.complete();
        history.pending!.complete();
        await tester.pumpAndSettle();
        await _disposeHome(tester);
      },
    );
  }
}

Future<void> _tapHome(WidgetTester tester) =>
    tester.tap(find.byIcon(TaskbarDestination.home.selectedIcon).hitTestable());

class _Layout extends AppLayoutStyleNotifier {
  _Layout(this.layout);
  final AppLayoutStyle layout;

  @override
  AppLayoutStyle? build() => layout;
}

Future<({_HomeData data, _ContinueWatching history, ScrollController scroll})>
_pumpHome(
  WidgetTester tester, {
  AppLayoutStyle? layout,
  bool disableAnimations = false,
  bool resumeFixture = false,
}) async {
  final phone = layout == null;
  debugDefaultTargetPlatformOverride = phone ? TargetPlatform.android : null;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  tester.view.physicalSize = phone
      ? const Size(390, 844)
      : const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final storage = _Storage();
  final data = _HomeData();
  final history = _ContinueWatching(resumeFixture: resumeFixture);
  final container = ProviderContainer(
    overrides: [
      storageServiceProvider.overrideWithValue(storage),
      generalSettingsProvider.overrideWith(_Settings.new),
      appLayoutStyleProvider.overrideWith(
        () => _Layout(layout ?? AppLayoutStyle.dock),
      ),
      activeProviderProvider.overrideWithValue(
        AnimeWitcherNativeProvider(Dio(), SettingsRepository(storage)),
      ),
      homeDataProvider.overrideWith(() => data),
      continueWatchingProvider.overrideWith(() => history),
      animeWitcherAccountControllerProvider.overrideWith(_Account.new),
      deviceProfileProvider.overrideWith((ref) async => const DeviceProfile()),
      originalHomeConfigurationProvider.overrideWith(
        (_) async => [
          for (final (order, (title, type, index)) in [
            ('مميز هذا الموسم', 'carousel', 'featured'),
            ('أكمل المشاهدة', 'continue_watching', ''),
            for (var i = 0; i < 10; i++) ('Section $i', 'anime', 'fixture_$i'),
          ].indexed)
            AnimeWitcherHomeSection(
              title: title,
              type: type,
              indexName: index,
              searchText: '',
              hitsPerPage: 10,
              order: order,
              enabled: true,
              autoScroll: false,
            ),
        ],
      ),
    ],
  );
  final router = GoRouter(
    initialLocation: '/home',
    routes: [
      StatefulShellRoute(
        navigatorContainerBuilder: AppScaffold.buildBranchContainer,
        builder: (context, state, shell) => AppScaffold(navigationShell: shell),
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/home',
                builder: (context, state) => const HomeScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/search',
                builder: (context, state) =>
                    const Scaffold(body: Text('Search page')),
              ),
            ],
          ),
        ],
      ),
    ],
  );
  addTearDown(container.dispose);
  addTearDown(router.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        routerConfig: router,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(disableAnimations: disableAnimations),
          child: M3ToastOverlay(child: child!),
        ),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      ),
    ),
  );
  await tester.pumpAndSettle();
  final scroll = tester
      .widget<CustomScrollView>(find.byType(CustomScrollView))
      .controller!;
  return (data: data, history: history, scroll: scroll);
}

Future<void> _pumpRefreshAnimations(WidgetTester tester) async {
  for (var frame = 0; frame < 30; frame++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _disposeHome(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  debugDefaultTargetPlatformOverride = null;
}
