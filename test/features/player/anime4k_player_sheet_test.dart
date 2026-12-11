import 'dart:ui' show Tristate;

import 'package:animewitcher/features/player/data/adaptive_line_source.dart';
import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/presentation/widgets/anime4k_player_sheet.dart';
import 'package:animewitcher/features/player/presentation/upscaling_labels.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<List<Anime4kMode>> _open(
  WidgetTester tester, {
  Anime4kMode mode = Anime4kMode.a,
  ValueChanged<AdaptiveLines>? onLines,
  AdaptiveLines lines = AdaptiveLines.off,
}) async {
  final chosen = <Anime4kMode>[];
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => Anime4kPlayerSheet.show(
                context: context,
                currentMode: mode,
                onModeSelected: chosen.add,
                lineStrength: onLines == null ? null : lines,
                onLineStrengthSelected: onLines,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return chosen;
}

void main() {
  setUp(() => TestWidgetsFlutterBinding.ensureInitialized());

  testWidgets('builds without throwing', (tester) async {
    // A regex whose lookbehind was never closed once threw on every build of
    // this panel, and a thrown widget paints as a plain grey box in release —
    // which reads as a broken picture rather than a crash. Nothing pumped
    // this widget at the time.
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await _open(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('ANIME4K'), findsOneWidget);
  });

  testWidgets('lists off and every mode, and nothing else', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await _open(tester);

    expect(find.text('إيقاف'), findsOneWidget);
    for (final mode in Anime4kMode.values) {
      if (mode == Anime4kMode.off) continue;
      expect(find.text('النمط ${mode.label}'), findsOneWidget);
    }

    // Setting the feature up belongs in settings; mid-episode the only
    // question is which mode is running.
    expect(find.text('الجودة'), findsNothing);
    expect(find.textContaining('للمقارنة'), findsNothing);
    expect(find.byType(Switch), findsNothing);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('describes the mode that is running', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await _open(tester, mode: Anime4kMode.b);
    expect(find.textContaining('ترميم أخف'), findsOneWidget);
  });

  testWidgets('choosing a mode reports it and closes', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final chosen = await _open(tester);

    await tester.tap(find.text('النمط C'));
    await tester.pumpAndSettle();

    expect(chosen, <Anime4kMode>[Anime4kMode.c]);
    expect(find.text('ANIME4K'), findsNothing, reason: 'the menu closed');
  });

  testWidgets('off is one of the choices here', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // In settings a switch owns on and off, because that is where the feature
    // is set up. In a menu of modes, off is simply the last one.
    final chosen = await _open(tester);
    await tester.tap(find.text('إيقاف'));
    await tester.pumpAndSettle();
    expect(chosen, <Anime4kMode>[Anime4kMode.off]);
  });
  testWidgets(
    'sets the complete Arabic line-strength choice with Anime4K Off',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final lines = <AdaptiveLines>[];
      final modes = await _open(
        tester,
        mode: Anime4kMode.off,
        onLines: lines.add,
      );
      final strong = find.text('قوي جدًا');
      await tester.ensureVisible(strong);
      await tester.pumpAndSettle();
      expect(strong.hitTestable(), findsOneWidget);
      await tester.tap(strong);
      await tester.pumpAndSettle();
      expect(modes, isEmpty);
      expect(lines, [AdaptiveLines.veryStrong]);
      expect(find.text('ANIME4K'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'selected mode is announced and visually marked without relying on color',
    (tester) async {
      await _open(tester);
      final active = find.text('النمط A');
      expect(
        tester.getSemantics(active).flagsCollection.isSelected,
        Tristate.isTrue,
      );
      expect(
        tester.getSemantics(find.text('النمط B')).flagsCollection.isSelected,
        Tristate.isFalse,
      );
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      expect(
        tester
            .getSize(
              find.ancestor(of: active, matching: find.byType(InkWell)).first,
            )
            .height,
        greaterThanOrEqualTo(48),
      );
    },
  );
  testWidgets(
    'off does not describe the original picture when independent line darkening is active',
    (tester) async {
      await _open(
        tester,
        mode: Anime4kMode.off,
        lines: AdaptiveLines.light,
        onLines: (_) {},
      );
      expect(find.textContaining('كما هي من المصدر'), findsNothing);
      expect(find.textContaining('تدكين الخطوط مفعّل'), findsOneWidget);
    },
  );
  for (final mode in [Anime4kMode.aa, Anime4kMode.bb]) {
    testWidgets(
      'an advanced mode describes the conditional extra restore for ${mode.label}',
      (tester) async {
        await _open(tester, mode: mode);
        expect(find.textContaining('بعد التكبير'), findsOneWidget);
        expect(find.textContaining('حجم النموذج ودقة العرض'), findsOneWidget);
      },
    );
  }
  testWidgets(
    '1030 one sheet opening accepts only the first of competing choices',
    (t) async {
      await t.binding.setSurfaceSize(const Size(1280, 960));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final chosen = await _open(t);
      final first = t.getCenter(find.text('النمط B'));
      final later = t.getCenter(find.text('النمط C'));
      await t.tapAt(first);
      // Keep the dialog's overlay mounted while its physical removal animates.
      await t.tapAt(later);
      await t.pumpAndSettle();
      expect(chosen, [Anime4kMode.b]);
      expect(find.text('ANIME4K'), findsNothing);
      expect(find.text('open').hitTestable(), findsOneWidget);
    },
  );

  testWidgets('1031 system Back cancels the sheet before a queued row tap', (
    t,
  ) async {
    await t.binding.setSurfaceSize(const Size(1280, 960));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final chosen = await _open(t);
    final row = t.getCenter(find.text('النمط B'));
    await t.binding.handlePopRoute();
    await t.tapAt(row);
    await t.pumpAndSettle();
    expect(chosen, isEmpty);
    expect(find.text('open').hitTestable(), findsOneWidget);
  });

  testWidgets(
    '1032 screen readers get distinct mode and line-strength groups',
    (t) async {
      await t.binding.setSurfaceSize(const Size(1280, 1200));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final semantics = t.ensureSemantics();
      try {
        await _open(t, lines: AdaptiveLines.strong, onLines: (_) {});
        final modes = find.bySemanticsLabel('الأوضاع');
        final strength = find.bySemanticsLabel(
          adaptiveLineTitle(t.element(find.text('ANIME4K'))),
        );
        expect(modes, findsOneWidget);
        expect(strength, findsOneWidget);
        final modesNode = t.getSemantics(modes);
        final strengthNode = t.getSemantics(strength);
        List<String> descendants(SemanticsNode root) {
          final labels = <String>[];
          root.visitChildren((child) {
            labels.add(child.label);
            labels.addAll(descendants(child));
            return true;
          });
          return labels;
        }

        expect(descendants(modesNode), contains('النمط A'));
        expect(descendants(modesNode), isNot(contains('قوي')));
        expect(descendants(strengthNode), contains('قوي'));
        expect(descendants(strengthNode), isNot(contains('النمط A')));
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    '1033 keyboard scroll reaches the last adaptive choice without applying a mode',
    (t) async {
      await t.binding.setSurfaceSize(const Size(440, 470));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final lines = <AdaptiveLines>[];
      final chosen = await _open(
        t,
        lines: AdaptiveLines.light,
        onLines: lines.add,
      );
      final veryStrong = find.text('قوي جدًا');
      final button = t.widget<InkWell>(
        find.ancestor(of: veryStrong, matching: find.byType(InkWell)).first,
      );
      bool focused() => identical(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<InkWell>(),
        button,
      );
      for (var presses = 0; !focused() && presses < 20; presses++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pumpAndSettle();
      }
      expect(focused(), isTrue);
      expect(veryStrong.hitTestable(), findsOneWidget);
      expect(lines, isEmpty);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(lines, [AdaptiveLines.veryStrong]);
      expect(chosen, isEmpty);
    },
  );

  testWidgets(
    '1034 switching Anime4K off does not reset independent line strength',
    (t) async {
      await t.binding.setSurfaceSize(const Size(1280, 960));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final lines = <AdaptiveLines>[];
      final chosen = await _open(
        t,
        lines: AdaptiveLines.strong,
        onLines: lines.add,
      );
      await t.tap(find.text('إيقاف').first);
      await t.pumpAndSettle();
      expect(chosen, [Anime4kMode.off]);
      expect(lines, isEmpty);
    },
  );
}
