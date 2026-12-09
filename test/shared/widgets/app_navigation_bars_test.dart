import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/navigation/taskbar_destination.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_navigation_bars.dart';
import 'package:animewitcher/shared/widgets/app_side_menu.dart';
import 'package:animewitcher/shared/widgets/custom_bottom_nav.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

const _destinations = <TaskbarDestination>[
  TaskbarDestination.home,
  TaskbarDestination.search,
  TaskbarDestination.manga,
  TaskbarDestination.library,
  TaskbarDestination.downloads,
];

Future<void> _pumpTopBar(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: AppTopBar(
              destinations: _destinations,
              currentBranchIndex: TaskbarDestination.home.branchIndex,
              overArtwork: false,
              onTap: (_) {},
              onNews: () {},
              onAccount: () {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

const _avatarOwner = AnimeWitcherProfile(
  documentId: 'offline-avatar',
  uid: 'offline-avatar-user',
  signInMethod: AnimeWitcherSignInMethod.email,
  userName: '  Raen  ',
  email: 'offline@example.invalid',
);

class _AvatarAccount extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot(profile: _avatarOwner);

  void publish(AnimeWitcherAccountSnapshot value) => state = AsyncData(value);
}

void main() {
  testWidgets(
    'navigation account button ignores seven invisible profile edits',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final account = _AvatarAccount();
      var taps = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(MemoryStorageService()),
            animeWitcherAccountControllerProvider.overrideWith(() => account),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: AppSideRail(
                  destinations: _destinations,
                  currentBranchIndex: 0,
                  onTap: (_) {},
                  onNews: () {},
                  onAccount: () => taps++,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final finder = find.byKey(const ValueKey('account-avatar-button'));
      expect(find.byTooltip('Raen'), findsOneWidget);
      expect(
        find.descendant(of: finder, matching: find.text('R')),
        findsOneWidget,
      );
      var replacements = 0;
      for (var index = 0; index < 7; index++) {
        final material = tester.widget<Material>(finder);
        account.publish(
          AnimeWitcherAccountSnapshot(
            profile: _avatarOwner.copyWith(bio: 'نص خاص $index'),
            lastSyncAt: DateTime.utc(2026, 12, 1, index),
          ),
        );
        await tester.pump();
        if (!identical(tester.widget<Material>(finder), material))
          replacements++;
      }
      debugPrint(
        'NAV0731 hidden_profile_edits=7 avatar_replacements=$replacements',
      );
      account.publish(
        AnimeWitcherAccountSnapshot(
          profile: _avatarOwner.copyWith(userName: 'Jana'),
        ),
      );
      await tester.pump();
      expect(find.byTooltip('Jana'), findsOneWidget);
      expect(
        find.descendant(of: finder, matching: find.text('J')),
        findsOneWidget,
      );
      expect(find.byTooltip('Raen'), findsNothing);
      await tester.tap(finder);
      expect(taps, 1);
      expect(tester.takeException(), isNull);
      expect(replacements, 0);
    },
  );

  for (final layout in ['rail', 'top', 'dock']) {
    testWidgets('$layout exposes the shared menu button on large screens', (
      tester,
    ) async {
      tester.view.physicalSize = Size(1280, layout == 'rail' ? 400 : 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var opened = 0;
      var newsOpened = 0;
      final bar = switch (layout) {
        'rail' => AppSideRail(
          destinations: _destinations,
          currentBranchIndex: 0,
          onTap: (_) {},
          onNews: () {},
          onAccount: () {},
        ),
        'top' => AppTopBar(
          destinations: _destinations,
          currentBranchIndex: 0,
          overArtwork: false,
          onTap: (_) {},
          onNews: () {},
          onAccount: () {},
        ),
        _ => CustomBottomNavBar(
          destinations: _destinations,
          currentBranchIndex: 0,
          onTap: (_) {},
          showMenu: true,
          onNews: () => newsOpened++,
        ),
      };
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(MemoryStorageService()),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: AppSideMenuScope(
                open: () => opened++,
                showPageButtons: layout != 'top',
                child: Align(alignment: Alignment.topLeft, child: bar),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('المزيد'), findsNothing);
      final menu = find.byKey(const ValueKey('app-side-menu-button'));
      final news = find.byIcon(Icons.newspaper_rounded);
      if (layout == 'dock') {
        expect(
          find.byKey(const ValueKey('account-avatar-button')),
          findsNothing,
        );
        expect(tester.getCenter(menu).dx, lessThan(tester.getCenter(news).dx));
        await tester.tap(news);
        expect(newsOpened, 1);
      } else if (layout == 'rail') {
        final gap = tester.getTopLeft(news).dy - tester.getBottomLeft(menu).dy;
        expect(gap, inInclusiveRange(0, 32));
        expect(
          tester.getCenter(news).dy,
          lessThan(
            tester
                .getCenter(find.byKey(const ValueKey('account-avatar-button')))
                .dy,
          ),
        );
      }
      await tester.tap(find.byKey(const ValueKey('app-side-menu-button')));
      expect(opened, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a tablet held upright keeps every page on the top bar', (
    tester,
  ) async {
    await _pumpTopBar(tester, const Size(800, 400));

    final account = tester.getRect(
      find.byKey(const ValueKey('account-avatar-button')),
    );
    for (final destination in _destinations) {
      final icon = find.byIcon(
        destination == TaskbarDestination.home
            ? destination.selectedIcon
            : destination.icon,
      );
      expect(icon, findsOneWidget, reason: destination.name);
      final rect = tester.getRect(icon);
      // On the bar, and clear of the account in the corner.
      expect(rect.left, greaterThan(account.right), reason: destination.name);
      expect(rect.right, lessThanOrEqualTo(800), reason: destination.name);
    }
    // Sized for a finger: tests run as a tablet would, not a desktop.
    final library = tester.widget<Icon>(
      find.byIcon(TaskbarDestination.library.icon),
    );
    expect(library.size, 24);
    expect(
      tester.getSize(find.byIcon(TaskbarDestination.library.icon)).height,
      24,
    );
    // Only the page showing is named; the rest keep their icons.
    expect(find.text('الرئيسية'), findsOneWidget);
    expect(find.text('المكتبة'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a wide window names every page', (tester) async {
    await _pumpTopBar(tester, const Size(1600, 400));
    expect(find.text('الرئيسية'), findsOneWidget);
    expect(find.text('المكتبة'), findsOneWidget);
    expect(find.text('AnimeWitcher'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
