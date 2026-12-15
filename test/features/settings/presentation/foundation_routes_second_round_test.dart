import 'dart:ui' as ui;

import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/window_controls_inset.dart';
import 'package:animewitcher/features/onboarding/first_run_setup_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_dialogs.dart';
import 'package:animewitcher/features/settings/presentation/widgets/stream_source_priority_dialog.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:animewitcher/shared/widgets/custom_widgets.dart';
import 'package:animewitcher/shared/widgets/live_previews.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/foundation_privacy_journey.dart';
import '../../../support/memory_storage_service.dart';

void size(WidgetTester t, double w, double h) {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = Size(w, h);
  addTearDown(t.view.reset);
}

Future<void> page(
  WidgetTester t,
  Widget child, {
  double scale = 1,
  bool reduced = false,
}) async {
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            disableAnimations: reduced,
          ),
          child: child!,
        ),
        home: child,
      ),
    ),
  );
  await t.pumpAndSettle();
}

Future<void> dialog(
  WidgetTester t,
  void Function(BuildContext, WidgetRef) open, {
  double scale = 1,
}) async {
  await page(
    t,
    Consumer(
      builder: (context, ref, _) => Scaffold(
        body: TextButton(
          onPressed: () => open(context, ref),
          child: const Text('فتح'),
        ),
      ),
    ),
    scale: scale,
  );
  await t.tap(find.text('فتح'));
  await t.pumpAndSettle();
}

Future<void> setup(WidgetTester t, {bool reduced = false}) async {
  await page(
    t,
    Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => showFirstRunSetup(context),
            child: const Text('بدء'),
          ),
        ),
      ),
    ),
    reduced: reduced,
  );
  await t.tap(find.text('بدء'));
  await t.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    // All toolbar cases below represent a phone surface, not desktop window chrome.
    debugWindowControlsInsetOverride = 0;
    addTearDown(() => debugWindowControlsInsetOverride = null);
  });
  setUpAll(() async {
    final font = FontLoader(AppTheme.appFontFamily);
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$w.ttf'));
    }
    await font.load();
  });

  testWidgets(
    '185 root toolbar does not ellipsize text to reserve nonexistent controls',
    (t) async {
      size(t, 300, 650);
      const title = 'الإعدادات';
      await page(
        t,
        const Scaffold(appBar: AppPageAppBar(title: title, canPop: false)),
        scale: 2,
      );
      expect(
        t.renderObject<RenderParagraph>(find.text(title)).didExceedMaxLines,
        isFalse,
      );
    },
  );
  testWidgets(
    '186 the standard screen title participates in heading navigation',
    (t) async {
      await openPrivacy(t);
      expect(
        t.getSemantics(find.text(privacyRouteName)).flagsCollection.isHeader,
        isTrue,
      );
    },
  );
  testWidgets(
    '187 real back remains on the physical left and clear of centered title',
    (t) async {
      size(t, 390, 844);
      await openPrivacy(t);
      final back = t.getRect(find.byType(AppBackButton)),
          title = t.getRect(find.text(privacyRouteName));
      expect(back.center.dx, lessThan(65));
      expect(back.right, lessThanOrEqualTo(title.left));
      expect(title.center.dx, closeTo(195, 1));
    },
  );
  testWidgets(
    '188 changed privacy settings can be saved without hunting below the fold',
    (t) async {
      size(t, 390, 650);
      await openPrivacy(t, scale: 1.4);
      await t.tap(find.text(favoritesLabel));
      await t.pumpAndSettle();
      expect(find.text(privacySave).hitTestable(), findsOneWidget);
      expect(
        t
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, privacySave),
            )
            .onPressed,
        isNotNull,
      );
    },
  );
  testWidgets(
    '189 final content switch can be read above the privacy footer and bottom safe area',
    (t) async {
      size(t, 390, 650);
      t.view.padding = const FakeViewPadding(bottom: 34);
      await openPrivacy(t, scale: 1.4);
      await t.tap(find.text(favoritesLabel));
      await t.pumpAndSettle();
      final last = find.text('إخفاء أنميات الإيتشي');
      await t.scrollUntilVisible(
        last,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await t.pumpAndSettle();
      final list = find.byType(ListView);
      await t.drag(list, const Offset(0, -950));
      await t.pumpAndSettle();
      expect(
        t.getRect(last).bottom,
        lessThan(t.getRect(find.text(privacySave)).top),
      );
      expect(t.getRect(find.text(privacySave)).bottom, lessThan(650 - 34));
    },
  );
  testWidgets(
    '190 a privacy switch announces the related preference and one toggled state',
    (t) async {
      size(t, 390, 844);
      await openPrivacy(t);
      final toggle = find.byType(Switch).first;
      final s = t.getSemantics(toggle).getSemanticsData();
      expect(s.label, contains(favoritesLabel));
      expect(s.flagsCollection.isToggled, ui.Tristate.isTrue);
      expect(s.hasAction(ui.SemanticsAction.tap), isTrue);
    },
  );
  testWidgets(
    '191 dirty Back preserves or discards the actual privacy draft by explicit choice',
    exercisePrivacyJourney,
  );
  testWidgets('192 clean Back leaves privacy without asking for confirmation', (
    t,
  ) async {
    size(t, 390, 844);
    await openPrivacy(t);
    await t.tap(find.byType(AppBackButton));
    await t.pumpAndSettle();
    expect(find.text(launchPrivacy).hitTestable(), findsOneWidget);
  });
  testWidgets(
    '193 a screen reader hears seek seconds and next value rather than slider percentages',
    (t) async {
      await dialog(t, (context, ref) => showDurationDialog(context, ref, 10));
      final adjustable = <SemanticsData>[];
      void collect(SemanticsNode node) {
        final data = node.getSemanticsData();
        if (data.hasAction(ui.SemanticsAction.increase)) adjustable.add(data);
        node.visitChildren((child) {
          collect(child);
          return true;
        });
      }

      collect(t.getSemantics(find.byType(Slider)));
      final data = adjustable.single;
      final l10n = AppLocalizations.of(t.element(find.byType(Slider)))!;
      expect(data.value, formatSeekDuration(10, l10n));
      expect(data.increasedValue, formatSeekDuration(15, l10n));
    },
  );
  testWidgets(
    '194 left arrow moves a focused RTL thumb to the left on screen',
    (t) async {
      await dialog(t, (context, ref) => showDurationDialog(context, ref, 10));
      final focus = t
          .widget<Focus>(
            find
                .descendant(
                  of: find.byType(CustomSlider),
                  matching: find.byType(Focus),
                )
                .first,
          )
          .focusNode!;
      focus.requestFocus();
      await t.pumpAndSettle();
      final old = t.widget<Slider>(find.byType(Slider)).value;
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pumpAndSettle();
      expect(t.widget<Slider>(find.byType(Slider)).value, old + 1);
      await t.pump(const Duration(milliseconds: 510));
    },
  );
  testWidgets(
    '195 a read-only slider must not swallow remote traversal or take focus',
    (t) async {
      final node = FocusNode();
      final previous = FocusNode();
      final next = FocusNode();
      addTearDown(node.dispose);
      addTearDown(previous.dispose);
      addTearDown(next.dispose);
      await page(
        t,
        Scaffold(
          body: Column(
            children: [
              TextButton(
                focusNode: previous,
                onPressed: () {},
                child: const Text('السابق'),
              ),
              CustomSlider(value: .5, focusNode: node),
              TextButton(
                focusNode: next,
                onPressed: () {},
                child: const Text('التالي'),
              ),
            ],
          ),
        ),
      );
      expect(node.canRequestFocus, isFalse);
      previous.requestFocus();
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pumpAndSettle();
      expect(next.hasPrimaryFocus, isTrue);
    },
  );
  testWidgets(
    '196 downloader slider help remains reachable at 200 percent in short landscape',
    (t) async {
      size(t, 620, 325);
      await dialog(
        t,
        (context, ref) => showDownloadPartsDialog(context, ref, 0),
        scale: 2,
      );
      expect(t.takeException(), isNull);
      final target = find.byType(CustomSlider);
      await t.ensureVisible(target);
      await t.pumpAndSettle();
      expect(target.hitTestable(), findsOneWidget);
      expect(find.text('إلغاء').hitTestable(), findsOneWidget);
    },
  );
  testWidgets(
    '197 system Back steps through first-run choices instead of trapping the viewer',
    (t) async {
      size(t, 390, 844);
      await setup(t);
      await t.tap(find.text('التالي'));
      await t.pumpAndSettle();
      expect(find.text('المشغل').hitTestable(), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('المظهر').hitTestable(), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.byType(FirstRunSetupScreen), findsOneWidget);
    },
  );
  testWidgets(
    '198 reduced-motion first-run replaces rather than crossfades large preview surfaces',
    (t) async {
      size(t, 1280, 950);
      await setup(t, reduced: true);
      expect(find.byType(HomeLayoutPreview), findsOneWidget);
      await t.tap(find.text('التالي'));
      await t.pump();
      await t.pump();
      expect(
        find.byType(HomeLayoutPreview),
        findsNothing,
        reason: 'Previous appearance preview must be unmounted, not fading out',
      );
      expect(find.byType(SeasonsBarPagePreview), findsOneWidget);
    },
  );
  testWidgets(
    '199 stream reorder grip accepts a 48 logical pixel interaction area',
    (t) async {
      await dialog(
        t,
        (context, ref) => showStreamQualityPriorityDialog(context, ref, []),
      );
      final grip = find.byType(ReorderableDragStartListener).first;
      expect(t.getSize(grip).shortestSide, greaterThanOrEqualTo(48));
      expect(grip.hitTestable(), findsOneWidget);
      final listener = t.renderObject<RenderBox>(grip);
      final edge = t.getTopLeft(grip) + const Offset(2, 2);
      expect(
        t
            .hitTestOnBinding(edge)
            .path
            .any((entry) => identical(entry.target, listener)),
        isTrue,
        reason: 'the padded corner must actually reach the reorder listener',
      );
    },
  );
  testWidgets(
    '200 resize radio announces the option name with its actual checked state',
    (t) async {
      await dialog(t, (context, ref) => showResizeDialog(context, ref, 'Fit'));
      final radio = find.byType(Radio<String>).first;
      final label = AppLocalizations.of(t.element(radio))!.fit;
      final s = t.getSemantics(radio).getSemanticsData();
      expect(s.label, contains(label));
      expect(s.hasAction(ui.SemanticsAction.tap), isTrue);
      expect(s.flagsCollection.isChecked, ui.CheckedState.isTrue);
    },
  );
}
