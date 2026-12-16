import 'package:animewitcher/core/navigation/taskbar_destination.dart';
import 'package:animewitcher/core/providers/interface_effects_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:animewitcher/shared/widgets/custom_bottom_nav.dart';
import 'package:animewitcher/shared/widgets/interface_effects_scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory_storage_service.dart';

void main() {
  test('both effects default to on and persist independently', () async {
    final storage = MemoryStorageService();
    ProviderContainer open() => ProviderContainer(
      overrides: [storageServiceProvider.overrideWithValue(storage)],
    );
    final first = open();
    expect(first.read(interfaceBlurProvider), isTrue);
    expect(first.read(cardFlightAnimationsProvider), isTrue);
    await first.read(interfaceBlurProvider.notifier).setEnabled(false);
    expect(first.read(cardFlightAnimationsProvider), isTrue);
    await first.read(cardFlightAnimationsProvider.notifier).setEnabled(false);
    first.dispose();

    final restored = open();
    addTearDown(restored.dispose);
    expect(restored.read(interfaceBlurProvider), isFalse);
    expect(restored.read(cardFlightAnimationsProvider), isFalse);
    await restored.read(interfaceBlurProvider.notifier).setEnabled(true);
    expect(restored.read(interfaceBlurProvider), isTrue);
    expect(restored.read(cardFlightAnimationsProvider), isFalse);
    final reopened = open();
    addTearDown(reopened.dispose);
    expect(reopened.read(interfaceBlurProvider), isTrue);
    expect(reopened.read(cardFlightAnimationsProvider), isFalse);
  });

  testWidgets('blur switch uses an opaque theme header and bypasses dock blur', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('en'),
          theme: ThemeData(scaffoldBackgroundColor: const Color(0xFF102030)),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (_, child) => InterfaceEffectsScope(child: child!),
          home: Scaffold(
            appBar: const AppPageAppBar(title: 'Header'),
            bottomNavigationBar: CustomBottomNavBar(
              currentBranchIndex: 0,
              destinations: const [
                TaskbarDestination.home,
                TaskbarDestination.search,
              ],
              onTap: (_) {},
            ),
            body: const SizedBox.expand(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final header = find.byType(AppProgressiveHeaderBackdrop);
    final tint = find.descendant(
      of: header,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).gradient != null,
      ),
    );
    final dock = find.descendant(
      of: find.byType(CustomBottomNavBar),
      matching: find.byType(BackdropFilter),
    );
    final headerSize = tester.getSize(header);
    final dockSize = tester.getSize(find.byType(CustomBottomNavBar));
    expect(tint, findsOneWidget);
    expect(tester.widget<BackdropFilter>(dock).enabled, isTrue);

    await container.read(interfaceBlurProvider.notifier).setEnabled(false);
    await tester.pumpAndSettle();
    expect(tint, findsNothing);
    final background = find.descendant(
      of: header,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is ColoredBox && widget.color == const Color(0xFF102030),
      ),
    );
    expect(background, findsOneWidget);
    expect(tester.getRect(background), tester.getRect(header));
    expect(
      find.descendant(of: header, matching: find.byType(BackdropFilter)),
      findsNothing,
    );
    expect(tester.widget<BackdropFilter>(dock).enabled, isFalse);
    expect(tester.getSize(header), headerSize);
    expect(tester.getSize(find.byType(CustomBottomNavBar)), dockSize);
    expect(container.read(cardFlightAnimationsProvider), isTrue);

    await container.read(interfaceBlurProvider.notifier).setEnabled(true);
    await tester.pumpAndSettle();
    expect(tint, findsOneWidget);
    expect(tester.widget<BackdropFilter>(dock).enabled, isTrue);
  });

  testWidgets('disabled CardFlight uses the original iOS page slide', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
      ],
    );
    addTearDown(container.dispose);
    await container
        .read(cardFlightAnimationsProvider.notifier)
        .setEnabled(false);

    late MaterialPageRoute<void> route;
    const source = ValueKey('effect-test-card');
    const page = ValueKey('effect-test-page');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.createDarkTheme(null),
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (_, child) => InterfaceEffectsScope(child: child!),
          home: Scaffold(
            body: Center(
              child: CardFlightSource.builder(
                builder: (context) => GestureDetector(
                  key: source,
                  onTap: () => CardFlight.run(context, () {
                    route = CardFlight.route<void>(
                      builder: (_) => const Scaffold(
                        key: page,
                        body: Text('Destination'),
                      ),
                    );
                    Navigator.of(context).push(route);
                  }),
                  child: const SizedBox(
                    width: 100,
                    height: 150,
                    child: ColoredBox(color: Colors.blue),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final slot = tester.getRect(find.byKey(source));
    final down = await tester.startGesture(slot.center);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.getRect(find.byKey(source)), slot);
    await down.up();
    await tester.pump();
    expect(CardFlight.isFlightRoute(route), isFalse);
    expect(route.transitionDuration, isNot(Duration.zero));
    expect(route.reverseTransitionDuration, isNot(Duration.zero));
    expect(CardFlight.isAnimating.value, isFalse);
    await tester.pump(const Duration(milliseconds: 80));
    final movingLeft = tester.getTopLeft(find.byKey(page)).dx;
    expect(movingLeft, greaterThan(0));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byKey(page)).dx, closeTo(0, 0.1));

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.getTopLeft(find.byKey(page)).dx, greaterThan(0));
    expect(CardFlight.isAnimating.value, isFalse);
    await tester.pumpAndSettle();
    expect(find.byKey(page), findsNothing);
    expect(find.byKey(source), findsOneWidget);
    expect(container.read(interfaceBlurProvider), isTrue);

    await container
        .read(cardFlightAnimationsProvider.notifier)
        .setEnabled(true);
    await tester.pump();
    await tester.tap(find.byKey(source));
    await tester.pump();
    expect(CardFlight.isFlightRoute(route), isTrue);
    expect(route.transitionDuration, isNot(Duration.zero));
    expect(route.reverseTransitionDuration, isNot(Duration.zero));
    expect(CardFlight.isAnimating.value, isTrue);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(CardFlight.isAnimating.value, isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
