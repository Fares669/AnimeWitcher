import 'package:animewitcher/features/search/presentation/search_query_keyboard.dart';
import 'package:animewitcher/shared/widgets/app_search_field.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _LocalEditor {
  final draft = TextEditingController();
  final editor = FocusNode(debugLabel: 'local Search editor');
  final clear = FocusNode(debugLabel: 'local Clear');
  final result = FocusNode(debugLabel: 'local result');
  int dismissals = 0;
  int visits = 0;

  void dispose() {
    editor.dispose();
    clear.dispose();
    result.dispose();
    draft.dispose();
  }
}

Future<_LocalEditor> _show(WidgetTester t, TextDirection direction) async {
  final fixture = _LocalEditor();
  addTearDown(fixture.dispose);
  fixture.editor.onKeyEvent = (_, event) => handleSearchQueryKey(
    event,
    value: fixture.draft.value,
    fallbackDirection: direction,
    clearButton: fixture.clear,
    onEscape: () {
      fixture.dismissals++;
      fixture.draft.clear();
    },
    focusResults: () {
      fixture.visits++;
      fixture.result.requestFocus();
      return true;
    },
  );
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Directionality(
          textDirection: direction,
          child: Column(
            children: [
              AppSearchField(
                controller: fixture.draft,
                focusNode: fixture.editor,
                hintText: 'البحث',
                suffixIcon: IconButton(
                  focusNode: fixture.clear,
                  onPressed: () {},
                  tooltip: 'مسح',
                  icon: const Icon(Icons.close),
                ),
              ),
              TextButton(
                focusNode: fixture.result,
                onPressed: () {},
                child: const Text('نتيجة محلية'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await t.tap(find.byType(TextField));
  await t.pump();
  expect(fixture.editor.hasPrimaryFocus, isTrue);
  return fixture;
}

Future<void> _input(
  WidgetTester t,
  _LocalEditor fixture,
  String text, {
  bool composing = true,
}) async {
  final expected = TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
    composing: composing
        ? TextRange(start: 0, end: text.length)
        : TextRange.empty,
  );
  t.testTextInput.updateEditingValue(expected);
  await t.pump();
  expect(fixture.draft.value, expected);
}

Future<void> _key(WidgetTester t, LogicalKeyboardKey key) async {
  await t.sendKeyEvent(key);
  await t.pump();
}

void main() {
  testWidgets('Search IME: Escape leaves the composing draft to the editor', (
    t,
  ) async {
    final fixture = await _show(t, TextDirection.ltr);
    await _input(t, fixture, 'かな');
    await _key(t, LogicalKeyboardKey.escape);
    debugPrint('Search IME Escape: dismissals=${fixture.dismissals}');
    expect(fixture.dismissals, 0);
    expect(fixture.draft.text, 'かな');
    expect(fixture.editor.hasPrimaryFocus, isTrue);
  });

  testWidgets(
    'Search IME: The RTL end arrow does not move composing focus to Clear',
    (t) async {
      final fixture = await _show(t, TextDirection.rtl);
      await _input(t, fixture, 'رحلة');
      await _key(t, LogicalKeyboardKey.arrowLeft);
      debugPrint(
        'Search IME end arrow: clear=${fixture.clear.hasPrimaryFocus}',
      );
      expect(fixture.clear.hasPrimaryFocus, isFalse);
      expect(fixture.editor.hasPrimaryFocus, isTrue);
    },
  );

  testWidgets(
    'Search IME: Down only moves to results after the candidate is committed',
    (t) async {
      final fixture = await _show(t, TextDirection.ltr);
      await _input(t, fixture, '候補');
      await _key(t, LogicalKeyboardKey.arrowDown);
      debugPrint('Search IME Down: visits=${fixture.visits}');
      expect(fixture.visits, 0);
      expect(fixture.editor.hasPrimaryFocus, isTrue);
      await _input(t, fixture, '候補', composing: false);
      await _key(t, LogicalKeyboardKey.arrowDown);
      expect(fixture.visits, 1);
      expect(fixture.result.hasPrimaryFocus, isTrue);
    },
  );

  testWidgets('Search IME: Escape still dismisses a non-composing draft', (
    t,
  ) async {
    final fixture = await _show(t, TextDirection.ltr);
    await _input(t, fixture, 'Anime', composing: false);
    await _key(t, LogicalKeyboardKey.escape);
    expect(fixture.dismissals, 1);
    expect(fixture.draft.text, isEmpty);
  });

  testWidgets('Search IME: The normal Latin end arrow still reaches Clear', (
    t,
  ) async {
    final fixture = await _show(t, TextDirection.rtl);
    await _input(t, fixture, 'Anime', composing: false);
    await _key(t, LogicalKeyboardKey.arrowRight);
    expect(fixture.clear.hasPrimaryFocus, isTrue);
  });
}
