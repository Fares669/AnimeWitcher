import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_search.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../home/presentation/discovery/phone_render.dart';

final _field = find.byType(TextField);
const _enter = LogicalKeyboardKey.enter;
const _tab = LogicalKeyboardKey.tab;
const _escape = LogicalKeyboardKey.escape;

class _Harness {
  final query = ValueNotifier('');
  final before = FocusNode(debugLabel: 'Before episode toolbar');
  final after = FocusNode(debugLabel: 'After episode toolbar');
  int outerEscapes = 0;
  int otherActivations = 0;

  Future<void> mount(WidgetTester tester, {required bool arabic}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = arabic
        ? const Size(320, 420)
        : const Size(1040, 500);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(query.dispose);
    addTearDown(before.dispose);
    addTearDown(after.dispose);
    await useDiscoveryFonts(tester);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: Locale(arabic ? 'ar' : 'en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme:
            (arabic
                    ? AppTheme.createDarkTheme(null)
                    : AppTheme.createLightTheme(null))
                .copyWith(platform: TargetPlatform.linux),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(arabic ? 2 : 1),
            disableAnimations: true,
          ),
          child: child!,
        ),
        home: Scaffold(
          body: RepaintBoundary(
            key: phoneRegion,
            child: Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: (node, event) {
                if (event is KeyDownEvent && event.logicalKey == _escape) {
                  outerEscapes++;
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextButton(
                      focusNode: before,
                      onPressed: () => otherActivations++,
                      child: Text(arabic ? 'المواسم' : 'Seasons'),
                    ),
                    EpisodeSearchButton(query: query),
                    TextButton(
                      focusNode: after,
                      onPressed: () => otherActivations++,
                      child: Text(arabic ? 'الترتيب' : 'Sort'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    before.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(_tab);
    await tester.sendKeyEvent(_enter);
    await tester.pumpAndSettle();
    expect(_field.hitTestable(), findsOneWidget);
    expect(tester.widget<TextField>(_field).focusNode!.hasPrimaryFocus, isTrue);
  }

  Future<void> type(WidgetTester tester) async {
    await tester.enterText(_field, '٨١');
    await tester.pumpAndSettle();
    expect(query.value, '٨١');
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  }
}

void main() {
  for (final arabic in [false, true]) {
    testWidgets('Details episode search: Escape returns keyboard focus to its launcher '
        '${arabic ? 'Arabic compact' : 'English wide'}', (tester) async {
      final harness = _Harness();
      await harness.mount(tester, arabic: arabic);
      await harness.type(tester);
      await tester.sendKeyEvent(_escape);
      await tester.pumpAndSettle();
      final launch = find.byTooltip(
        arabic ? 'ابحث عن حلقة' : 'Find an episode',
      );
      expect(launch.hitTestable(), findsOneWidget);
      expect(tester.getSize(launch).shortestSide, greaterThanOrEqualTo(44));
      expect(_field, findsNothing);
      expect(harness.query.value, isEmpty);
      expect(harness.outerEscapes, 0);
      await captureDiscovery(tester, arabic ? 'ar-escape' : 'en-escape');

      await tester.sendKeyEvent(_enter);
      await tester.pumpAndSettle();
      final reopened = _field.evaluate().length;
      debugPrint(
        'details search Escape: reopened=$reopened, other actions=${harness.otherActivations}',
      );
      expect(reopened, 1, reason: 'Enter should reopen without another Tab');
      expect(harness.otherActivations, 0);
      expect(
        tester.widget<TextField>(_field).focusNode!.hasPrimaryFocus,
        isTrue,
      );
      await harness.unmount(tester);
    });
  }

  testWidgets('Details episode search: Escape while Clear has keyboard focus', (
    tester,
  ) async {
    final harness = _Harness();
    await harness.mount(tester, arabic: false);
    await harness.type(tester);
    await tester.sendKeyEvent(_tab);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(_field).focusNode!.hasFocus, isFalse);
    expect(harness.after.hasFocus, isFalse);
    expect(find.byTooltip('Clear').hitTestable(), findsOneWidget);

    await tester.sendKeyEvent(_escape);
    await tester.pumpAndSettle();
    final retainedEditor = _field.evaluate().length;
    debugPrint(
      'details search Clear/Escape: retainedEditor=$retainedEditor, outerEscapes=${harness.outerEscapes}',
    );
    expect(
      harness.outerEscapes,
      0,
      reason: 'Escape belongs to the open search',
    );
    expect(retainedEditor, 0);
    expect(harness.query.value, isEmpty);
    await tester.sendKeyEvent(_enter);
    await tester.pumpAndSettle();
    expect(_field.hitTestable(), findsOneWidget);
    expect(harness.otherActivations, 0);
    await harness.unmount(tester);
  });

  testWidgets('Details episode search: an outside focus move is not stolen', (
    tester,
  ) async {
    final harness = _Harness();
    await harness.mount(tester, arabic: true);
    harness.after.requestFocus();
    await tester.pumpAndSettle();
    expect(_field, findsNothing);
    expect(harness.after.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(_enter);
    await tester.pumpAndSettle();
    expect(harness.otherActivations, 1);
    expect(_field, findsNothing);
    expect(harness.query.value, isEmpty);
    await harness.unmount(tester);
  });
}
