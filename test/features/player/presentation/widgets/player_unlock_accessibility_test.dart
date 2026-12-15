import 'dart:ui' show SemanticsAction;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_control_components.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons_200.dart';

import '../../../../support/arabic_surface_capture.dart';

const _shotKey = ValueKey('locked-player-preview');
const _unlock = ValueKey('locked-player-unlock');

Future<void> _mount(
  WidgetTester tester, {
  required Locale locale,
  required FocusNode before,
  required FocusNode unlock,
  required FocusNode after,
  required VoidCallback onUnlock,
  bool isTv = false,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      theme: AppTheme.createDarkTheme(null),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => PlayerLtr(
            child: RepaintBoundary(
              key: _shotKey,
              child: ColoredBox(
                color: const Color(0xFF232632),
                child: FocusTraversalGroup(
                  policy: WidgetOrderTraversalPolicy(),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Focus(
                          focusNode: before,
                          child: const SizedBox.shrink(),
                        ),
                        PlayerActionButton(
                          key: _unlock,
                          icon: LucideIcons200.lock,
                          label: AppLocalizations.of(context)!.unlock,
                          focusNode: unlock,
                          isTv: isTv,
                          onTap: onUnlock,
                        ),
                        Focus(focusNode: after, child: const SizedBox.shrink()),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  before.requestFocus();
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    await loadArabicSurfaceFonts();
    await (FontLoader('packages/lucide_icons_flutter/Lucide200')..addFont(
          rootBundle.load(
            'packages/lucide_icons_flutter/assets/build_font/LucideVariable-w200.ttf',
          ),
        ))
        .load();
  });

  testWidgets('P589 Unlock has one traversal stop and one named tap action', (
    tester,
  ) async {
    final before = FocusNode(debugLabel: 'before_unlock');
    final unlock = FocusNode(debugLabel: 'unlock');
    final after = FocusNode(debugLabel: 'after_unlock');
    addTearDown(before.dispose);
    addTearDown(unlock.dispose);
    addTearDown(after.dispose);
    tester.view
      ..physicalSize = const Size(390, 300)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final observations = <(int, String, String, String)>[];
    for (final language in ['ar', 'en']) {
      var activations = 0;
      await _mount(
        tester,
        locale: Locale(language),
        before: before,
        unlock: unlock,
        after: after,
        isTv: true,
        onUnlock: () => activations++,
      );
      expect(before.hasPrimaryFocus, isTrue);
      // Capture an identical focused frame independently of either
      // implementation's actual traversal order.
      unlock.requestFocus();
      await tester.pumpAndSettle();
      expect(unlock.hasPrimaryFocus, isTrue);
      expect(
        tester.getSize(find.byKey(_unlock)).height,
        greaterThanOrEqualTo(44),
      );
      final label = language == 'ar' ? 'فتح القفل' : 'Unlock';
      final matching = tester.semantics
          .simulatedAccessibilityTraversal()
          .where((node) => node.label.contains(label))
          .toList();
      final speech = [
        for (final node in matching)
          if (node.getSemanticsData().hasAction(SemanticsAction.tap))
            node.label.replaceAll('\n', ' | '),
      ];
      await captureArabicSurface(tester, _shotKey, 'player-unlock-$language');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(activations, 1);
      before.requestFocus();
      await tester.pumpAndSettle();
      Future<String> nextStop() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        if (unlock.hasPrimaryFocus) return 'unlock';
        if (unlock.hasFocus) return 'inner';
        if (after.hasPrimaryFocus) return 'after';
        return 'unexpected';
      }

      final first = await nextStop();
      final second = await nextStop();
      final inButton = unlock.traversalDescendants.length;
      debugPrint(
        'UNLOCK589 $language childStops=$inButton tab=$first,$second '
        'tapLabels=$speech',
      );
      observations.add((inButton, first, second, speech.join('; ')));
    }
    expect(observations, [
      (0, 'unlock', 'after', 'فتح القفل'),
      (0, 'unlock', 'after', 'Unlock'),
    ]);
  });

  testWidgets(
    'P590 Unlock still accepts touch, remote, and spoken activation once',
    (tester) async {
      final before = FocusNode();
      final unlock = FocusNode();
      final after = FocusNode();
      addTearDown(before.dispose);
      addTearDown(unlock.dispose);
      addTearDown(after.dispose);
      var activations = 0;
      await _mount(
        tester,
        locale: const Locale('ar'),
        before: before,
        unlock: unlock,
        after: after,
        onUnlock: () => activations++,
      );
      final button = find.byKey(_unlock);
      expect(button.hitTestable(), findsOneWidget);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(activations, 1);
      unlock.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(activations, 2);
      final spokenButton = tester.semantics
          .simulatedAccessibilityTraversal()
          .singleWhere(
            (node) =>
                node.label.contains('فتح القفل') &&
                node.getSemanticsData().hasAction(SemanticsAction.tap),
          );
      spokenButton.owner!.performAction(spokenButton.id, SemanticsAction.tap);
      await tester.pumpAndSettle();
      expect(activations, 3);
      expect(tester.takeException(), isNull);
    },
  );
}
