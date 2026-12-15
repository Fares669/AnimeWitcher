import 'package:animewitcher/features/search/presentation/widgets/search_start_page.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _newest = 'العنوان الجديد';
const _older = 'العنوان السابق';
const _firstLong = 'رحلة بعيدة';
const _short = 'نجم';
const _nextLong = 'أطول مغامرة تبدأ من نهاية العالم وتصل إلى كوكب بعيد';

class _History {
  _History(List<String> entries) : recent = ValueNotifier(entries);

  final ValueNotifier<List<String>> recent;
  final input = FocusNode(debugLabel: 'Search input');
  final submitted = <String>[];
  final removed = <String>[];

  void dispose() {
    recent.dispose();
    input.dispose();
  }
}

Future<_History> _show(
  WidgetTester tester,
  List<String> entries, {
  double width = 620,
}) async {
  final history = _History(entries);
  addTearDown(history.dispose);
  tester.view.physicalSize = Size(width, 550);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Scaffold(
        body: Column(
          children: [
            TextField(focusNode: history.input),
            // The route's real history rail, fed only synthetic, in-memory
            // snapshots. This test never loads the actual history service.
            ValueListenableBuilder<List<String>>(
              valueListenable: history.recent,
              builder: (context, titles, _) => SearchStartPage(
                recents: titles,
                onRecent: history.submitted.add,
                onRemoveRecent: (title) {
                  history.removed.add(title);
                  history.recent.value = [
                    for (final item in titles)
                      if (item != title) item,
                  ];
                },
                onClearRecents: () {},
                onRequestSearchFocus: history.input.requestFocus,
              ),
            ),
          ],
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return history;
}

Finder _chip(String title) =>
    find.byKey(ValueKey<String>('search-recent-$title'));

Finder _erase(String title) =>
    find.byTooltip('إزالة «$title» من عمليات البحث الأخيرة');

bool _focusWithin(WidgetTester tester, Finder target) {
  final anchor = tester.element(target);
  final focused = FocusManager.instance.primaryFocus?.context;
  if (focused == anchor) return true;
  var contains = false;
  focused?.visitAncestorElements((element) {
    contains = identical(element, anchor);
    return !contains;
  });
  return contains;
}

bool _mainButtonFocused(WidgetTester tester, String title) =>
    tester.widget<InputChip>(_chip(title)).focusNode!.hasPrimaryFocus;

Future<void> _tabUntil(WidgetTester tester, bool Function() selected) async {
  for (var presses = 0; presses < 12 && !selected(); presses++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
  }
  expect(selected(), isTrue, reason: 'Target must be reachable by Tab');
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'Search recent removal: Enter on the erase icon focuses the surviving search',
    (tester) async {
      final history = await _show(tester, const [_newest, _older]);
      await _tabUntil(tester, () => _focusWithin(tester, _erase(_newest)));
      expect(_mainButtonFocused(tester, _newest), isFalse);
      await _key(tester, LogicalKeyboardKey.enter);
      expect(history.removed, [_newest]);
      expect(history.submitted, isEmpty);
      expect(_chip(_newest), findsNothing);
      final hasFocus = _mainButtonFocused(tester, _older);
      debugPrint('Recent erase then next chip focused=$hasFocus');
      expect(hasFocus, isTrue);
      await _key(tester, LogicalKeyboardKey.enter);
      expect(history.submitted, [_older]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Search recent removal: Enter on the last erase icon returns to editing',
    (tester) async {
      final history = await _show(tester, const [_newest]);
      await _tabUntil(tester, () => _focusWithin(tester, _erase(_newest)));
      await _key(tester, LogicalKeyboardKey.enter);
      expect(history.removed, [_newest]);
      expect(history.submitted, isEmpty);
      expect(find.byType(InputChip), findsNothing);
      debugPrint(
        'Final recent erase then input focused=${history.input.hasPrimaryFocus}',
      );
      expect(history.input.hasPrimaryFocus, isTrue);
      await tester.enterText(find.byType(TextField), 'بحث جديد');
      expect(find.text('بحث جديد'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Search recent removal: Delete reveals the newly focused result in the narrow RTL rail',
    (tester) async {
      final history = await _show(tester, const [
        _firstLong,
        _short,
        _nextLong,
        'أخير',
      ], width: 320);
      await _tabUntil(tester, () => _mainButtonFocused(tester, _short));
      expect(_chip(_short).hitTestable(), findsOneWidget);
      await _key(tester, LogicalKeyboardKey.delete);
      expect(history.removed, [_short]);
      expect(history.submitted, isEmpty);
      final area = tester.getRect(_chip(_nextLong));
      final scroller = find.descendant(
        of: find.byType(SearchStartPage),
        matching: find.byType(Scrollable),
      );
      final viewport = tester.getRect(scroller);
      debugPrint('Narrow recent deletion: next chip=$area, viewport=$viewport');
      expect(_mainButtonFocused(tester, _nextLong), isTrue);
      expect(area.left, greaterThanOrEqualTo(viewport.left - 0.1));
      expect(area.right, lessThanOrEqualTo(viewport.right + 0.1));
      expect(_erase(_nextLong).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Search recent removal: Touch removal of an unfocused chip keeps editing focus',
    (tester) async {
      final history = await _show(tester, const [_newest, _older]);
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      expect(history.input.hasPrimaryFocus, isTrue);
      await tester.tap(_erase(_newest).hitTestable());
      await tester.pumpAndSettle();
      expect(history.removed, [_newest]);
      expect(history.recent.value, [_older]);
      expect(history.submitted, isEmpty);
      expect(history.input.hasPrimaryFocus, isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}
