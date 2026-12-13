import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_rating_actions.dart'
    as hero;
import 'package:animewitcher/features/details/presentation/widgets/details_ratings_row.dart'
    as panel;
import 'package:animewitcher/features/details/presentation/widgets/scale_rating_bar.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
// Tests open only the local chooser and examine its return value. They
// deliberately do not instantiate any account, submission or provider layer.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../home/presentation/discovery/phone_render.dart';

const _cancel = 'إلغاء', _clear = 'مسح التقييم', _confirm = 'تأكيد';
const _title = 'تفاصيل تجريبية', _overlay = 'فوق التقييم';
const _phone = Size(390, 844);
Finder get _dialog => find.byType(AlertDialog);
Finder get _bar => find.byType(ScaleRatingBar);
Finder _score(int n) => find.descendant(of: _bar, matching: find.text('$n'));
Finder _button(String label) => find.ancestor(
  of: find.text(label),
  matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
);
VoidCallback _queued(WidgetTester t, String label) =>
    t.widget<ButtonStyleButton>(_button(label)).onPressed!;
Future<void> _press(WidgetTester t, Finder target) async {
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target.hitTestable());
  await t.pumpAndSettle();
}

final class _DialogVisit {
  final stack = GlobalKey<NavigatorState>();
  final results = <int?>[];
  void cover() {
    unawaited(
      stack.currentState!.push<int>(
        MaterialPageRoute<int>(
          builder: (_) => const Scaffold(body: Center(child: Text(_overlay))),
        ),
      ),
    );
  }
}

Future<_DialogVisit> _open(
  WidgetTester t, {
  bool glass = false,
  bool dark = false,
  Size size = _phone,
  double scale = 1,
  int rating = 6,
  Color? underlying,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(t.view.reset);
  await useDiscoveryFonts(t);
  final visit = _DialogVisit();
  final theme = dark
      ? AppTheme.createDarkTheme(null)
      : AppTheme.createLightTheme(null);
  await t.pumpWidget(
    RepaintBoundary(
      key: phoneRegion,
      child: MaterialApp(
        navigatorKey: visit.stack,
        locale: const Locale('ar'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: theme,
        debugShowCheckedModeBanner: false,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: const Scaffold(body: SizedBox.shrink()),
      ),
    ),
  );
  await t.pumpAndSettle();
  unawaited(
    visit.stack.currentState!.push<int>(
      MaterialPageRoute<int>(
        builder: (context) => Scaffold(
          backgroundColor: underlying,
          body: Center(
            child: TextButton(
              onPressed: () async {
                final choose = glass
                    ? hero.showAnimeRatingDialog
                    : panel.showAnimeRatingDialog;
                visit.results.add(await choose(context, initialRating: rating));
              },
              child: const Text(_title),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  await t.tap(find.text(_title).hitTestable());
  await t.pumpAndSettle();
  expect(_dialog, findsOneWidget);
  return visit;
}

double _ratio(Color ink, Color surface) {
  final a = Color.alphaBlend(ink, surface).computeLuminance() + .05,
      b = surface.computeLuminance() + .05;
  return math.max(a, b) / math.min(a, b);
}

Color _dialogSurface(WidgetTester t) {
  final theme = Theme.of(t.element(_bar));
  return theme.dialogTheme.backgroundColor ??
      theme.colorScheme.surfaceContainerHigh;
}

Color _star(WidgetTester t, bool filled) => t
    .widget<Icon>(
      find
          .descendant(
            of: _bar,
            matching: find.byIcon(
              filled ? Icons.star_rounded : Icons.star_border_rounded,
            ),
          )
          .first,
    )
    .color!;
Rect _rendered(WidgetTester t, String text, int a, int b) {
  final paragraph = t.renderObject<RenderParagraph>(find.text(text));
  final boxes = paragraph.getBoxesForSelection(
    TextSelection(baseOffset: a, extentOffset: b),
  );
  return boxes.single.toRect();
}

void main() {
  testWidgets(
    'Score chooser: The chosen numerator appears before the denominator inside an Arabic score',
    (t) async {
      await _open(t);
      await captureDiscovery(t, 'rating-dialog-light');
      final six = _rendered(t, '6 /10', 0, 1),
          ten = _rendered(t, '6 /10', 3, 5);
      debugPrint('SCORE_GLYPHS six=${six.left} ten=${ten.left}');
      expect(six.right, lessThanOrEqualTo(ten.left));
      expect(Directionality.of(t.element(_dialog)), TextDirection.rtl);
    },
  );
  testWidgets(
    'Score chooser: Glass dialog places clear and cancel on the right and confirm on the same row',
    (t) async {
      await _open(t, glass: true, dark: true, size: const Size(390, 844));
      final clear = t.getCenter(_button(_clear));
      final cancel = t.getCenter(_button(_cancel));
      final confirm = t.getCenter(_button(_confirm));
      expect(clear.dy, closeTo(cancel.dy, 1));
      expect(confirm.dy, closeTo(clear.dy, 1));
      // In RTL: clear is furthest right, cancel is next, confirm is on the left.
      expect(clear.dx, greaterThan(cancel.dx));
      expect(cancel.dx, greaterThan(confirm.dx));
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Score chooser: Assistive feedback identifies a new score and its scale without submitting',
    (t) async {
      final v = await _open(t, glass: true);
      await _press(t, _score(9));
      final result = find.bySemanticsLabel('التقييم: 9 من 10');
      expect(result, findsOneWidget);
      expect(t.getSemantics(result).flagsCollection.isLiveRegion, isTrue);
      expect(find.bySemanticsLabel('التقييم: 6 من 10'), findsNothing);
      expect(v.results, isEmpty);
    },
  );
  testWidgets(
    'Score chooser: A second confirmation in the same frame cannot dismiss Details',
    (t) async {
      final v = await _open(t);
      final replay = _queued(t, _confirm);
      await t.tap(find.text(_confirm));
      replay();
      await t.pumpAndSettle();
      expect(v.results, [6]);
      expect(find.text(_title).hitTestable(), findsOneWidget);
    },
  );
  testWidgets(
    'Score chooser: A covered removal cannot close an unrelated page or clear the score',
    (t) async {
      final v = await _open(t, glass: true);
      final held = _queued(t, _clear);
      v.cover();
      await t.pumpAndSettle();
      held();
      await t.pumpAndSettle();
      expect(find.text(_overlay), findsOneWidget);
      expect(v.results, isEmpty);
      v.stack.currentState!.pop();
      await t.pumpAndSettle();
      expect(find.text('6 /10'), findsOneWidget);
      await _press(t, find.text(_cancel));
      expect(v.results, [null]);
    },
  );
  testWidgets(
    'Score chooser: A delayed cancel callback after dismissal is harmless',
    (t) async {
      final v = await _open(t);
      final held = _queued(t, _cancel);
      await _press(t, find.text(_cancel));
      expect(held, returnsNormally);
      await t.pumpAndSettle();
      expect(find.text(_title), findsOneWidget);
      expect(v.results, [null]);
    },
  );
  testWidgets(
    'Score chooser: Scoring on a covered dialog cannot rewrite its pending selection',
    (t) async {
      final v = await _open(t);
      final held = t.widget<ScaleRatingBar>(_bar).onChanged!;
      v.cover();
      await t.pumpAndSettle();
      held(10);
      await t.pump();
      v.stack.currentState!.pop();
      await t.pumpAndSettle();
      expect(find.text('6 /10'), findsOneWidget);
      expect(v.results, isEmpty);
    },
  );
  testWidgets(
    'Score chooser: A star action after disposing the chooser cannot set state on a retired widget',
    (t) async {
      final v = await _open(t, glass: true);
      final held = t
          .widget<InkWell>(
            find.ancestor(of: _score(4), matching: find.byType(InkWell)).first,
          )
          .onTap!;
      await _press(t, find.text(_cancel));
      expect(held, returnsNormally);
      await t.pumpAndSettle();
      expect(v.results, [null]);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Score chooser: A quick confirmation returns the new glass selection before the next layout',
    (t) async {
      final v = await _open(t, glass: true);
      final held = _queued(t, _confirm);
      await t.tap(_score(8).hitTestable());
      held();
      await t.pumpAndSettle();
      expect(v.results, [8]);
      expect(find.text(_title), findsOneWidget);
    },
  );
  testWidgets(
    'Score chooser: A quick ordinary confirmation keeps the actual new input',
    (t) async {
      final v = await _open(t);
      final held = _queued(t, _confirm);
      await t.tap(_score(3).hitTestable());
      held();
      await t.pumpAndSettle();
      expect(v.results, [3]);
      expect(find.text(_title), findsOneWidget);
    },
  );
  testWidgets(
    'Score chooser: Cancel after selecting a new score still returns null',
    (t) async {
      final v = await _open(t);
      await _press(t, _score(8));
      expect(find.text('8 /10'), findsOneWidget);
      await _press(t, find.text(_cancel));
      expect(v.results, [null]);
    },
  );
  testWidgets(
    'Score chooser: Explicit removal stays different from cancellation',
    (t) async {
      final v = await _open(t, glass: true);
      await _press(t, find.text(_clear));
      expect(v.results, [0]);
      expect(find.text(_title), findsOneWidget);
    },
  );
  testWidgets(
    'Score chooser: An unrated work does not expose a destructive choice or premature confirmation',
    (t) async {
      final v = await _open(t, rating: 0);
      expect(t.widget<ButtonStyleButton>(_button(_confirm)).onPressed, isNull);
      expect(find.text(_clear), findsNothing);
      await _press(t, _score(10));
      await _press(t, find.text(_confirm));
      expect(v.results, [10]);
    },
  );
  testWidgets(
    'Score chooser: The filled choice is distinct from the regular light sheet',
    (t) async {
      await _open(t);
      final ratio = _ratio(_star(t, true), _dialogSurface(t));
      debugPrint('SCORE_FILLED ratio=$ratio');
      expect(ratio, greaterThanOrEqualTo(3));
    },
  );
  testWidgets(
    'Score chooser: The unselected outline remains legible on the cream dialog',
    (t) async {
      await _open(t);
      final ratio = _ratio(_star(t, false), _dialogSurface(t));
      debugPrint('SCORE_OUTLINE ratio=$ratio');
      expect(ratio, greaterThanOrEqualTo(3));
    },
  );
  testWidgets(
    'Score chooser: A dark dialog retains its brand fill and readable adjacent choices',
    (t) async {
      await _open(t, dark: true);
      await captureDiscovery(t, 'rating-dialog-dark');
      expect(_star(t, true), AppTheme.animeWitcherAccent);
      final ratio = _ratio(_star(t, false), _dialogSurface(t));
      debugPrint('SCORE_DARK_OUTLINE ratio=$ratio');
      expect(ratio, greaterThanOrEqualTo(3));
    },
  );
  testWidgets(
    'Score chooser: A bright glass chooser over black art keeps enough contrast for the score',
    (t) async {
      await _open(t, glass: true, underlying: Colors.black);
      await captureDiscovery(t, 'rating-glass-dark-art');
      final panel = t
          .widgetList<DecoratedBox>(
            find.ancestor(of: _bar, matching: find.byType(DecoratedBox)),
          )
          .map((w) => w.decoration)
          .whereType<BoxDecoration>()
          .firstWhere((d) => d.color != null && d.border != null);
      final surface = Color.alphaBlend(panel.color!, Colors.black);
      final ink = t
          .renderObject<RenderParagraph>(find.text('6 /10'))
          .text
          .style!
          .color!;
      final ratio = _ratio(ink, surface);
      debugPrint('SCORE_GLASS ratio=$ratio surface=$surface ink=$ink');
      expect(ratio, greaterThanOrEqualTo(4.5));
    },
  );
  testWidgets(
    'Score chooser: A translucent dark surface still differentiates empty stars over white artwork',
    (t) async {
      await _open(t, glass: true, dark: true, underlying: Colors.white);
      final panel = t
          .widgetList<DecoratedBox>(
            find.ancestor(of: _bar, matching: find.byType(DecoratedBox)),
          )
          .map((w) => w.decoration)
          .whereType<BoxDecoration>()
          .firstWhere((d) => d.color != null && d.border != null);
      final barrier = ModalRoute.of(t.element(_bar))!.barrierColor!;
      final surface = Color.alphaBlend(
        panel.color!,
        Color.alphaBlend(barrier, Colors.white),
      );
      final ratio = _ratio(_star(t, false), surface);
      debugPrint('SCORE_GLASS_OUTLINE ratio=$ratio');
      expect(ratio, greaterThanOrEqualTo(3));
    },
  );
  testWidgets(
    'Score chooser: A zero score is announced as not yet chosen rather than a previous vote',
    (t) async {
      await _open(t, rating: 0);
      expect(find.bySemanticsLabel('لم تحدد تقييمًا بعد'), findsOneWidget);
    },
  );
  testWidgets(
    'Score chooser: Accessibility type cannot split ten into two vertically stacked digits',
    (t) async {
      await _open(t, glass: true, scale: 4, size: const Size(360, 820));
      await t.ensureVisible(_score(10));
      await t.pumpAndSettle();
      final p = t.renderObject<RenderParagraph>(_score(10));
      final boxes = p.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: 2),
      );
      debugPrint('SCORE_TEN_BOXES $boxes');
      expect(boxes, hasLength(1));
      expect(p.didExceedMaxLines, isFalse);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Score chooser: A short enlarged standard dialog keeps the score choices and all three actions usable',
    (t) async {
      final v = await _open(t, size: const Size(560, 230), scale: 3);
      expect(t.takeException(), isNull);
      await _press(t, _score(9));
      await _press(t, find.text(_confirm));
      expect(v.results, [9]);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Score chooser: Large-type glass actions stay reachable after selecting the final star',
    (t) async {
      final v = await _open(
        t,
        size: const Size(320, 560),
        scale: 2.5,
        glass: true,
      );
      await _press(t, _score(10));
      await _press(t, find.text(_confirm));
      expect(v.results, [10]);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Score chooser: Escape from the keyboard leaves the prior route and reports no selection',
    (t) async {
      final v = await _open(t, dark: true);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(v.results, [null]);
      expect(find.text(_title), findsOneWidget);
    },
  );
  testWidgets(
    'Score chooser: A rating row that becomes read only immediately drops its uncommitted hover',
    (t) async {
      final enabled = ValueNotifier(true);
      addTearDown(enabled.dispose);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: ValueListenableBuilder<bool>(
                valueListenable: enabled,
                builder: (_, active, _) => ScaleRatingBar(
                  rating: 2,
                  enabled: active,
                  onChanged: active ? (_) {} : null,
                ),
              ),
            ),
          ),
        ),
      );
      final mouse = await t.createGesture(kind: ui.PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(t.getCenter(find.bySemanticsLabel('9')));
      await t.pump();
      expect(find.byIcon(Icons.star_rounded), findsNWidgets(9));
      enabled.value = false;
      await t.pumpAndSettle();
      expect(find.byIcon(Icons.star_rounded), findsNWidgets(2));
    },
  );
}
