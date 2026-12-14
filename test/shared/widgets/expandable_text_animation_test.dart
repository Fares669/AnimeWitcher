import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/expandable_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show debugOnProfilePaint;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('show more and show less animate the story height', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    const story =
        'A very long story that needs several lines to render. '
        'A very long story that needs several lines to render. '
        'A very long story that needs several lines to render. '
        'A very long story that needs several lines to render. '
        'A very long story that needs several lines to render.';

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(
          body: SizedBox(
            width: 220,
            child: ExpandableText(
              key: ValueKey<String>('story'),
              text: story,
              maxLines: 2,
            ),
          ),
        ),
      ),
    );

    final reveal = find.byKey(
      const ValueKey<String>('expandable-text-size-transition'),
    );
    expect(reveal, findsOneWidget);
    final collapsed = tester.getSize(reveal).height;

    await tester.tap(find.text('عرض المزيد'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final mid = tester.getSize(reveal).height;

    await tester.pumpAndSettle();
    final expanded = tester.getSize(reveal).height;

    expect(mid, greaterThan(collapsed));
    expect(mid, lessThan(expanded));

    await tester.tap(find.text('عرض أقل'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final collapsing = tester.getSize(reveal).height;
    expect(collapsing, lessThan(expanded));
    expect(collapsing, greaterThan(collapsed));
  });

  testWidgets('keyboard glow does not repaint the story and leaves no layer', (
    tester,
  ) async {
    final manager = FocusManager.instance;
    final previousMode = manager.highlightStrategy;
    manager.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() => manager.highlightStrategy = previousMode);

    const story = 'An adventure begins.\nA second line.\nA final line.';
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: ExpandableText(text: story, maxLines: 2)),
      ),
    );

    final more = find.text('Show more');
    final section = find.byType(ExpandableText);
    final storyText = tester.renderObject(find.text(story));
    final label = tester.renderObject(more);
    final before = tester.getRect(more);
    final glow = find.descendant(
      of: section,
      matching: find.byType(DecoratedBox),
    );
    final boundaries = find.descendant(
      of: section,
      matching: find.byType(RepaintBoundary),
    );
    double strength() =>
        (tester.widget<DecoratedBox>(glow).decoration as BoxDecoration)
            .color!
            .a;
    expect(boundaries, findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 17));
    final start = strength();
    expect(start, greaterThan(0));

    final paints = <RenderObject>{};
    final previous = debugOnProfilePaint;
    try {
      debugOnProfilePaint = paints.add;
      await tester.pump(const Duration(milliseconds: 48));
    } finally {
      debugOnProfilePaint = previous;
    }
    expect(strength(), greaterThan(start));
    expect(paints, contains(tester.renderObject(glow)));
    expect(paints, isNot(contains(storyText)));
    expect(paints, isNot(contains(label)));
    expect(tester.getRect(more), before);

    final focus = Focus.of(tester.element(more), createDependency: false);
    final layer = tester.renderObject(boundaries).debugLayer!;
    focus.unfocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 27));
    focus.requestFocus();
    await tester.pumpAndSettle();
    expect(focus.hasPrimaryFocus, isTrue);
    expect(strength(), closeTo(0.22, 0.001));

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Show less'), findsOneWidget);
    expect(focus.hasPrimaryFocus, isTrue);
    focus.unfocus();
    await tester.pumpAndSettle();
    expect(boundaries, findsNothing);
    expect(layer.attached, isFalse);
    expect(find.text('Show less'), findsOneWidget);
  });

  testWidgets('a later long synopsis does not inherit a removed button glow', (
    tester,
  ) async {
    final manager = FocusManager.instance;
    final previousMode = manager.highlightStrategy;
    manager.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() => manager.highlightStrategy = previousMode);

    const long = 'الجزء الأول\nالجزء الثاني\nالخاتمة';
    final story = ValueNotifier(long);
    addTearDown(story.dispose);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            width: 96,
            child: ValueListenableBuilder<String>(
              valueListenable: story,
              builder: (_, text, _) => ExpandableText(text: text, maxLines: 2),
            ),
          ),
        ),
      ),
    );

    final more = find.text('عرض المزيد');
    final section = find.byType(ExpandableText);
    final boundaries = find.descendant(
      of: section,
      matching: find.byType(RepaintBoundary),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(boundaries, findsOneWidget);
    final before = tester.getRect(more);

    story.value = 'أهلاً';
    await tester.pumpAndSettle();
    expect(more, findsNothing);
    expect(boundaries, findsNothing);
    story.value = long;
    await tester.pumpAndSettle();
    expect(tester.getRect(more), before);
    expect(
      Focus.of(tester.element(more), createDependency: false).hasFocus,
      isFalse,
    );
    expect(boundaries, findsNothing);
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(find.text('عرض أقل'), findsOneWidget);
  });
}
