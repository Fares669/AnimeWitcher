import 'dart:ui' as ui show SemanticsAction, Tristate;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_hero_actions.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/arabic_surface_capture.dart';

const _surface = ValueKey('primary-action-surface');
const _pill = ValueKey('details-primary-material');

typedef _SpokenAction = ({
  String label,
  bool button,
  ui.Tristate enabled,
  bool activates,
});

List<_SpokenAction> _announced(WidgetTester tester, String caption) => [
  for (final node in tester.semantics.simulatedAccessibilityTraversal())
    if (node.label.contains(caption))
      (
        label: node.label.replaceAll('\n', ' | '),
        button: node.getSemanticsData().flagsCollection.isButton,
        enabled: node.getSemanticsData().flagsCollection.isEnabled,
        activates: node.getSemanticsData().hasAction(ui.SemanticsAction.tap),
      ),
];

String _caption(BuildContext context, bool manga) {
  final labels = AppLocalizations.of(context)!;
  return manga
      ? labels.localeName == 'ar'
            ? 'تابع · الفصل 18'
            : 'Continue · Chapter 18'
      : labels.playEpisodeOnly(labels.resume, 28);
}

Future<String> _mount(
  WidgetTester tester, {
  required bool arabic,
  required bool manga,
  required bool available,
  required FocusNode before,
  required FocusNode after,
  required VoidCallback invoke,
}) async {
  String? name;
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme:
          (arabic
                  ? AppTheme.createDarkTheme(null)
                  : AppTheme.createLightTheme(null))
              .copyWith(platform: TargetPlatform.linux),
      locale: Locale(arabic ? 'ar' : 'en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(arabic ? 2 : 1),
          disableAnimations: true,
        ),
        child: child!,
      ),
      home: RepaintBoundary(
        key: _surface,
        child: Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Builder(
                builder: (context) {
                  final caption = name = _caption(context, manga);
                  final colors = Theme.of(context).colorScheme;
                  return FocusTraversalGroup(
                    policy: WidgetOrderTraversalPolicy(),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Focus(
                          focusNode: before,
                          child: const SizedBox.shrink(),
                        ),
                        // This is the same production pill helper and child
                        // composition used by both Details Play and Read.
                        buildDetailsHeroPrimaryPill(
                          label: caption,
                          background: colors.primary,
                          materialKey: _pill,
                          onTap: available ? invoke : null,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                manga
                                    ? Icons.menu_book_rounded
                                    : Icons.play_arrow_rounded,
                                size: manga ? 22 : 24,
                                color: colors.onPrimary,
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  caption,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: colors.onPrimary,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        Focus(focusNode: after, child: const SizedBox.shrink()),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return name!;
}

void main() {
  setUpAll(loadArabicSurfaceFonts);

  for (final (arabic, manga, size, shot) in [
    (true, false, const Size(320, 400), 'play-ar-dark-200'),
    (false, true, const Size(840, 360), 'read-en-light-100'),
  ]) {
    testWidgets('Details primary action has one spoken enabled button: $shot', (
      tester,
    ) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final before = FocusNode();
      final after = FocusNode();
      addTearDown(before.dispose);
      addTearDown(after.dispose);
      var invocations = 0;
      final caption = await _mount(
        tester,
        arabic: arabic,
        manga: manga,
        available: true,
        before: before,
        after: after,
        invoke: () => invocations++,
      );
      final pill = find.byKey(_pill);
      expect(find.text(caption), findsOneWidget);
      expect(pill.hitTestable(), findsOneWidget);
      expect(tester.getSize(pill).height, kDetailsHeroActionHeight);
      await captureArabicSurface(tester, _surface, '$shot-enabled');

      final observed = _announced(tester, caption);
      debugPrint('DETAILS_PRIMARY_READY $shot $observed');
      final spokenAction = tester.semantics
          .simulatedAccessibilityTraversal()
          .singleWhere(
            (node) =>
                node.label.contains(caption) &&
                node.getSemanticsData().hasAction(ui.SemanticsAction.tap),
          );
      spokenAction.owner!.performAction(
        spokenAction.id,
        ui.SemanticsAction.tap,
      );
      await tester.pumpAndSettle();
      expect(invocations, 1);

      await tester.tap(pill);
      await tester.pumpAndSettle();
      expect(invocations, 2);
      before.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(invocations, 3);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(after.hasPrimaryFocus, isTrue);
      expect(tester.takeException(), isNull);

      expect(observed, [
        (
          label: caption,
          button: true,
          enabled: ui.Tristate.isTrue,
          activates: true,
        ),
      ], reason: 'exact spoken enabled action once with its state');
    });
  }

  testWidgets(
    'Details primary action announces a disabled state then recovers',
    (tester) async {
      tester.view
        ..physicalSize = const Size(390, 400)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final before = FocusNode();
      final after = FocusNode();
      addTearDown(before.dispose);
      addTearDown(after.dispose);
      var invocations = 0;
      Future<String> show({required bool available}) => _mount(
        tester,
        arabic: true,
        manga: true,
        available: available,
        before: before,
        after: after,
        invoke: () => invocations++,
      );
      final caption = await show(available: false);
      final pill = find.byKey(_pill);
      final disabledRect = tester.getRect(pill);
      final disabled = _announced(tester, caption);
      debugPrint('DETAILS_PRIMARY_DISABLED $disabled');
      await captureArabicSurface(tester, _surface, 'read-ar-dark-200-disabled');

      await tester.tap(pill);
      await tester.pumpAndSettle();
      before.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(after.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(invocations, 0);

      expect(await show(available: true), caption);
      expect(tester.getRect(pill), disabledRect);
      await tester.tap(pill);
      await tester.pumpAndSettle();
      expect(invocations, 1);
      expect(tester.takeException(), isNull);

      expect(disabled, [
        (
          label: caption,
          button: true,
          enabled: ui.Tristate.isFalse,
          activates: false,
        ),
      ], reason: 'unavailable CTA has one explicitly disabled announcement');
    },
  );
}
