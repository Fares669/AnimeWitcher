import 'dart:ui' as ui;

import 'package:animewitcher/features/search/presentation/widgets/search_action_buttons.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderCustomPaint, RenderParagraph, debugOnProfilePaint;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final _filter = find.byTooltip('الفلاتر');
final _spinner = find.byType(CircularProgressIndicator);

class _FilterFixture {
  final busy = ValueNotifier(false);
  final outside = FocusNode(debugLabel: 'Unrelated action');
  int requested = 0;
  int outsideActions = 0;

  void open() {
    requested++;
    busy.value = true;
  }

  void dispose() {
    busy.dispose();
    outside.dispose();
  }
}

Future<_FilterFixture> _show(WidgetTester tester) async {
  final fixture = _FilterFixture();
  final platform = debugDefaultTargetPlatformOverride;
  debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  addTearDown(() {
    debugDefaultTargetPlatformOverride = platform;
    fixture.dispose();
  });
  await tester.pumpWidget(
    MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SearchActionButtons(
                showSort: false,
                sortValue: 'default',
                sortItems: const [],
                onSortSelected: (_) {},
                onFilterPressed: fixture.open,
                sortTooltip: 'الترتيب',
                filterTooltip: 'الفلاتر',
                sortIcon: Icons.swap_vert_rounded,
                sortSystemImage: 'arrow.up.arrow.down',
                filterLoading: fixture.busy,
              ),
              TextButton(
                focusNode: fixture.outside,
                onPressed: () => fixture.outsideActions++,
                child: const Text('متابعة'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return fixture;
}

bool _filterFocused(WidgetTester tester) {
  final anchor = tester.element(_filter);
  final focused = FocusManager.instance.primaryFocus?.context;
  if (focused == anchor) return true;
  var contains = false;
  focused?.visitAncestorElements((element) {
    contains = identical(element, anchor);
    return !contains;
  });
  return contains;
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pump();
}

void main() {
  testWidgets('Search filter progress paints without repainting its neighbor', (
    tester,
  ) async {
    final fixture = await _show(tester);
    await _key(tester, LogicalKeyboardKey.tab);
    await _key(tester, LogicalKeyboardKey.enter);
    expect(fixture.requested, 1);
    // Let the keyboard focus highlight settle; progress keeps ticking.
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 16));
    final neighbor = tester.renderObject<RenderParagraph>(find.text('متابعة'));
    final ring = tester.renderObject<RenderCustomPaint>(
      find.descendant(of: _spinner, matching: find.byType(CustomPaint)),
    );
    final previous = debugOnProfilePaint;
    var ringPainted = false;
    var neighborPainted = false;
    try {
      debugOnProfilePaint = (object) {
        ringPainted |= identical(object, ring);
        neighborPainted |= identical(object, neighbor);
        previous?.call(object);
      };
      await tester.pump(const Duration(milliseconds: 16));
    } finally {
      debugOnProfilePaint = previous;
    }
    expect(ringPainted, isTrue);
    expect(neighborPainted, isFalse);
    expect(_filterFocused(tester), isTrue);
    fixture.busy.value = false;
    await tester.pumpAndSettle();
  });

  testWidgets(
    'Search pending filter: Loading does not strand a keyboard user away from retry',
    (tester) async {
      final fixture = await _show(tester);
      await _key(tester, LogicalKeyboardKey.tab);
      expect(_filterFocused(tester), isTrue);
      await _key(tester, LogicalKeyboardKey.enter);
      expect(fixture.requested, 1);
      expect(_spinner, findsOneWidget);
      final pendingFocus = _filterFocused(tester);
      final semantics = tester.ensureSemantics();
      try {
        await tester.pump();
        final data = tester.getSemantics(_spinner).getSemanticsData();
        expect(data.flagsCollection.isEnabled, ui.Tristate.isFalse);
        expect(data.hasAction(ui.SemanticsAction.tap), isFalse);
      } finally {
        semantics.dispose();
      }
      await _key(tester, LogicalKeyboardKey.enter);
      await tester.tapAt(tester.getCenter(_spinner));
      await tester.pump();
      expect(fixture.requested, 1);
      expect(fixture.outsideActions, 0);

      fixture.busy.value = false; // The options returned, without navigation.
      await tester.pumpAndSettle();
      final readyFocus = _filterFocused(tester);
      debugPrint(
        'Search filter keyboard retry: focus while busy=$pendingFocus; after=$readyFocus',
      );
      expect([pendingFocus, readyFocus], [true, true]);
      await _key(tester, LogicalKeyboardKey.enter);
      expect(fixture.requested, 2);
      expect(fixture.outsideActions, 0);
      fixture.busy.value = false;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Search pending filter: Tab can leave loading and stays outside on completion',
    (tester) async {
      final fixture = await _show(tester);
      await _key(tester, LogicalKeyboardKey.tab);
      await _key(tester, LogicalKeyboardKey.enter);
      expect(fixture.requested, 1);
      await _key(tester, LogicalKeyboardKey.tab);
      expect(fixture.outside.hasPrimaryFocus, isTrue);
      fixture.busy.value = false;
      await tester.pumpAndSettle();
      expect(fixture.outside.hasPrimaryFocus, isTrue);
      await _key(tester, LogicalKeyboardKey.enter);
      expect(fixture.outsideActions, 1);
      expect(fixture.requested, 1);
      expect(tester.takeException(), isNull);
    },
  );
}
