import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/navigation/taskbar_destination.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_side_menu.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Account extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

const _menu = ValueKey<String>('app-side-menu-button');
const _close = ValueKey<String>('app-side-menu-close');
const _scrim = ValueKey<String>('app-side-menu-scrim');

Future<void> _pump(
  WidgetTester tester, {
  bool reduced = false,
  FocusNode? pageControl,
  ValueChanged<TaskbarDestination>? onDestination,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    tester.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        animeWitcherAccountControllerProvider.overrideWith(_Account.new),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: child!,
        ),
        home: AppSideMenuShell(
          destinations: const [
            TaskbarDestination.home,
            TaskbarDestination.search,
          ],
          currentBranchIndex: TaskbarDestination.home.branchIndex,
          onDestination: onDestination ?? (_) {},
          onAccount: () {},
          canOpen: () => true,
          canPopWhenClosed: true,
          onBackWhenClosed: () {},
          child: Scaffold(
            body: Column(
              children: [
                const AppSideMenuButton(),
                TextButton(
                  focusNode: pageControl,
                  onPressed: () {},
                  child: const Text('زر الصفحة'),
                ),
                const Expanded(child: Center(child: Text('سطح الصفحة'))),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

FocusNode _closeFocus(WidgetTester tester) {
  final icon = find.descendant(
    of: find.byKey(_close, skipOffstage: false),
    matching: find.byIcon(Icons.close_rounded, skipOffstage: false),
    skipOffstage: false,
  );
  return Focus.of(tester.element(icon));
}

bool _publishedLabel(WidgetTester tester, String label) {
  final root = tester
      .binding
      .renderViews
      .single
      .owner!
      .semanticsOwner!
      .rootSemanticsNode!;
  bool found = false;
  void visit(SemanticsNode node) {
    found = found || node.getSemanticsData().label.contains(label);
    node.visitChildren((child) {
      if (!found) visit(child);
      return !found;
    });
  }

  visit(root);
  return found;
}

void main() {
  testWidgets(
    '1073 open menu hides the covered page actions from accessibility',
    (t) async {
      await _pump(t);
      expect(_publishedLabel(t, 'زر الصفحة'), isTrue);
      await t.tap(find.byKey(_menu));
      await t.pumpAndSettle();
      expect(find.byKey(_scrim), findsOneWidget);
      expect(_publishedLabel(t, 'زر الصفحة'), isFalse);
      expect(_publishedLabel(t, 'الرئيسية'), isTrue);
      expect(find.byKey(_close).hitTestable(), findsOneWidget);
    },
  );

  testWidgets('1074 inactive offstage drawer cannot acquire focus', (t) async {
    await _pump(t);
    final node = _closeFocus(t);
    expect(node.canRequestFocus, isFalse);
    node.requestFocus();
    await t.pumpAndSettle();
    expect(node.hasFocus, isFalse);
    expect(find.byKey(_scrim), findsNothing);
  });

  testWidgets(
    '1075 reduced motion opens and closes the side menu without an animated slide',
    (t) async {
      await _pump(t, reduced: true);
      await t.tap(find.byKey(_menu));
      await t.pump();
      expect(
        t.getTopLeft(find.byKey(_scrim)).dx,
        AppSideMenuShell.menuWidthFor(390),
      );
      await t.tap(find.byKey(_close));
      await t.pump();
      expect(find.byKey(_scrim), findsNothing);
    },
  );

  testWidgets(
    '1076 interrupted edge drag restores the previous closed drawer state',
    (t) async {
      await _pump(t);
      final drag = await t.startGesture(t.getCenter(find.text('سطح الصفحة')));
      await drag.moveBy(const Offset(30, 0));
      await t.pump();
      await drag.moveBy(const Offset(60, 0));
      await t.pump();
      expect(find.byKey(_scrim), findsOneWidget);
      await drag.cancel();
      await t.pumpAndSettle();
      expect(find.byKey(_scrim), findsNothing);
      expect(find.text('سطح الصفحة').hitTestable(), findsOneWidget);
    },
  );

  testWidgets('1077 keyboard Escape dismisses the active drawer', (t) async {
    await _pump(t);
    await t.tap(find.byKey(_menu));
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.byKey(_scrim), findsNothing);
  });

  testWidgets(
    '1078 open drawer blocks keyboard shortcuts and focus inside the covered page',
    (t) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      await _pump(t, pageControl: node);
      node.requestFocus();
      await t.pump();
      expect(node.hasPrimaryFocus, isTrue);
      await t.tap(find.byKey(_menu));
      await t.pumpAndSettle();
      node.requestFocus();
      await t.pumpAndSettle();
      expect(node.canRequestFocus, isFalse);
      expect(node.hasPrimaryFocus, isFalse);
      await t.tap(find.byKey(_close));
      await t.pumpAndSettle();
      node.requestFocus();
      await t.pump();
      expect(node.hasPrimaryFocus, isTrue);
    },
  );
}
