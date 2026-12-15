import 'dart:ui' as ui;

import 'package:animewitcher/features/search/presentation/widgets/search_action_buttons.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_search_field.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _LocalSearch {
  _LocalSearch(bool initiallyBusy) : busy = ValueNotifier(initiallyBusy);

  final ValueNotifier<bool> busy;
  final text = TextEditingController(text: 'رحلة');
  final field = FocusNode(debugLabel: 'synthetic search field');
  final clear = FocusNode(debugLabel: 'synthetic clear');
  int clears = 0;

  void dispose() {
    text.dispose();
    field.dispose();
    clear.dispose();
    busy.dispose();
  }
}

Future<_LocalSearch> _show(WidgetTester t, {bool initiallyBusy = false}) async {
  final fixture = _LocalSearch(initiallyBusy);
  addTearDown(fixture.dispose);
  await t.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 300,
            child: ValueListenableBuilder<bool>(
              valueListenable: fixture.busy,
              builder: (context, busy, _) => AppSearchField(
                controller: fixture.text,
                focusNode: fixture.field,
                hintText: 'ابحث عن انمي',
                suffixIcon: SearchFieldClearButton(
                  focusNode: fixture.clear,
                  searching: busy,
                  onPressed: () {
                    fixture.clears++;
                    fixture.text.clear();
                    fixture.field.requestFocus();
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  return fixture;
}

void main() {
  testWidgets(
    'Search clear focus: A screen reader can learn that the search is busy and still clear it',
    (t) async {
      final semantics = t.ensureSemantics();
      try {
        final fixture = await _show(t);
        final action = find.byTooltip('مسح').hitTestable();
        expect(t.getSemantics(action).getSemanticsData().value, isEmpty);
        fixture.busy.value = true;
        await t.pump();
        final node = t.getSemantics(action);
        final state = node.getSemanticsData();
        debugPrint(
          'Search clear semantics: value="${state.value}" live=${state.flagsCollection.isLiveRegion}',
        );
        expect(state.value, 'جارٍ البحث');
        expect(state.flagsCollection.isLiveRegion, isTrue);
        expect('${state.label}${state.tooltip}', contains('مسح'));
        expect(state.hasAction(ui.SemanticsAction.tap), isTrue);
        expect(find.text('جارٍ البحث'), findsNothing);
        node.owner!.performAction(node.id, ui.SemanticsAction.tap);
        await t.pump();
        expect(fixture.clears, 1);
        fixture.busy.value = false;
        await t.pumpAndSettle();
        final idle = t.getSemantics(action).getSemanticsData();
        expect(idle.value, isEmpty);
        expect(idle.flagsCollection.isLiveRegion, isFalse);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'Search clear focus: A progress ring does not interrupt keyboard clearing',
    (t) async {
      final fixture = await _show(t);
      fixture.field.requestFocus();
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      expect(fixture.clear.hasPrimaryFocus, isTrue);

      fixture.busy.value = true;
      await t.pump();
      await t.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      final retainedAtStart = fixture.clear.hasPrimaryFocus;

      fixture.busy.value = false;
      await t.pumpAndSettle();
      final retainedAtEnd = fixture.clear.hasPrimaryFocus;
      debugPrint(
        'Search clear keyboard: start=$retainedAtStart end=$retainedAtEnd',
      );
      expect([retainedAtStart, retainedAtEnd], [true, true]);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      expect(fixture.clears, 1);
      expect(fixture.text.text, isEmpty);
      expect(fixture.field.hasPrimaryFocus, isTrue);
    },
  );

  testWidgets(
    'Search clear focus: The busy decoration does not intercept an explicit touch',
    (t) async {
      final fixture = await _show(t, initiallyBusy: true);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await t.tap(find.byTooltip('مسح').hitTestable());
      await t.pump();
      expect(fixture.clears, 1);
      expect(fixture.field.hasPrimaryFocus, isTrue);
    },
  );

  testWidgets(
    'Search clear focus: An unselected clear button never steals editing focus',
    (t) async {
      final fixture = await _show(t);
      fixture.field.requestFocus();
      await t.pump();
      fixture.busy.value = true;
      await t.pump();
      fixture.busy.value = false;
      await t.pumpAndSettle();
      expect(fixture.field.hasPrimaryFocus, isTrue);
      expect(fixture.clears, 0);
      expect(fixture.text.text, 'رحلة');
    },
  );
}
