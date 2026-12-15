import 'dart:async';
import 'dart:ui' show SemanticsFlag;

import 'package:animewitcher/features/player/presentation/widgets/next_episode_overlay.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_prompt_placement.dart';
import 'package:animewitcher/features/player/presentation/widgets/skip_segment_overlay.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

part 'next_episode_readability_cases.dart';

const _caption = 'الحلقة ١٥٨: Arc Spade';
const _story = 'الحلقة ١٥٩ - نهاية معركة مملكة سبيد';

void main() {
  group('up next surface', _registerNextReadability);

  testWidgets('up next retains its actions while the episode frame grows', (
    tester,
  ) async {
    final height = ValueNotifier(230.0);
    addTearDown(height.dispose);
    var dismissed = 0;
    await _mount(
      tester,
      child: ValueListenableBuilder<double>(
        valueListenable: height,
        child: Stack(
          children: [_next(metadata: true, onDismiss: () => dismissed++)],
        ),
        builder: (_, value, child) =>
            SizedBox(width: 370, height: value, child: child),
      ),
    );

    final close = find.byType(IconButton);
    final button = tester.widget<IconButton>(close);
    final title = tester.widget<Text>(find.text(_caption));
    final card = find.byType(BackdropFilter);
    final initial = tester.getRect(card);
    for (final value in [256.0, 328.0, 477.0, 610.0]) {
      height.value = value;
      await tester.pump();
      expect(tester.widget(close), same(button));
      expect(tester.widget(find.text(_caption)), same(title));
      expect(close.hitTestable(), findsOneWidget);
    }
    expect(tester.getRect(card).height, greaterThan(initial.height));
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(dismissed, 1);
  });

  testWidgets('869 compact next prompt respects the left safe inset', (
    tester,
  ) async {
    await _mount(
      tester,
      size: const Size(320, 420),
      insets: const EdgeInsets.only(left: 64),
      child: _next(),
    );
    final card = tester.getRect(find.text(_caption));
    expect(card.left, greaterThanOrEqualTo(64));
    // The full card starts ahead of its padding, not at the text.
    final painted = tester.getRect(find.byType(BackdropFilter));
    expect(painted.left, greaterThanOrEqualTo(64));
  });

  testWidgets('870 short iOS next prompt keeps dismiss above video chrome', (
    tester,
  ) async {
    var dismissed = 0;
    await _mount(
      tester,
      size: const Size(740, 300),
      insets: const EdgeInsets.fromLTRB(48, 10, 48, 21),
      scale: 2,
      child: _next(metadata: true, onSkip: () {}, onDismiss: () => dismissed++),
    );
    expect(tester.takeException(), isNull);
    final close = find.byIcon(Icons.close);
    expect(tester.getRect(close).top, greaterThanOrEqualTo(10));
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(dismissed, 1);
  });

  testWidgets('871 compact next dismiss is named in the semantics tree', (
    tester,
  ) async {
    await _mount(tester, child: _next());
    final close = MaterialLocalizations.of(
      tester.element(find.byType(NextEpisodeOverlay)),
    ).closeButtonTooltip;
    expect(find.bySemanticsLabel(close), findsOneWidget);
  });

  testWidgets('872 compact next dismiss has a full touch target', (
    tester,
  ) async {
    var dismissed = 0;
    var played = 0;
    await _mount(
      tester,
      child: _next(onDismiss: () => dismissed++, onPlay: () => played++),
    );
    final close = tester.getCenter(find.byIcon(Icons.close));
    await tester.tapAt(close + const Offset(21, 0));
    await tester.pumpAndSettle();
    expect((dismissed, played), (1, 0));
  });

  testWidgets('873 compact next action exposes a localized Play Now name', (
    tester,
  ) async {
    await _mount(tester, child: _next());
    final l10n = AppLocalizations.of(
      tester.element(find.byType(NextEpisodeOverlay)),
    )!;
    final node = tester.getSemantics(find.bySemanticsLabel(l10n.playNow));
    expect(node.getSemanticsData().hasFlag(SemanticsFlag.isButton), isTrue);
  });

  testWidgets('874 Arabic next title uses RTL inside physical LTR chrome', (
    tester,
  ) async {
    await _mount(tester, child: _next());
    final caption = find.text(_caption);
    expect(Directionality.of(tester.element(caption)), TextDirection.ltr);
    expect(tester.widget<Text>(caption).textDirection, TextDirection.rtl);
  });

  testWidgets('875 story jump owns action before a waiting autoplay', (
    tester,
  ) async {
    var skipped = 0;
    var played = 0;
    await _mount(
      tester,
      child: _next(
        playing: true,
        onSkip: () => skipped++,
        onPlay: () => played++,
      ),
    );
    final story = find.textContaining(_story);
    await tester.tap(story);
    await tester.pump();
    await tester.pump(const Duration(seconds: 16));
    expect((skipped, played), (1, 0));
  });

  testWidgets('876 double story tap never dispatches two requests', (
    tester,
  ) async {
    var skipped = 0;
    final choice = Completer<void>();
    await _mount(
      tester,
      child: _next(
        onSkip: () {
          skipped++;
          return choice.future;
        },
      ),
    );
    final story = find.textContaining(_story);
    await tester.tap(story);
    await tester.pump();
    await tester.tap(story);
    expect(skipped, 1);
    choice.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('877 filler jump has separate action label and touch height', (
    tester,
  ) async {
    await _mount(tester, child: _next(onSkip: () {}));
    final story = find.textContaining(_story);
    final ink = find.ancestor(of: story, matching: find.byType(InkWell)).first;
    expect(tester.getSize(ink).height, greaterThanOrEqualTo(48));
    expect(find.bySemanticsLabel(RegExp(_story)), findsAtLeastNWidgets(1));
  });

  testWidgets('878 long filler destination can wrap rather than lose title', (
    tester,
  ) async {
    await _mount(
      tester,
      size: const Size(340, 620),
      scale: 1.5,
      child: _next(onSkip: () {}),
    );
    final paragraph = tester.renderObject<RenderParagraph>(
      find.textContaining(_story),
    );
    // RenderParagraph's actual layout is what determines clipping.
    expect(paragraph.didExceedMaxLines, isFalse);
  });

  testWidgets('879 next prompt ignores entrance motion on reduce-motion', (
    tester,
  ) async {
    var played = 0;
    await _mount(
      tester,
      settle: false,
      reduceMotion: true,
      child: _next(onPlay: () => played++),
    );
    final prompt = find.byType(NextEpisodeOverlay);
    final slide = tester.widget<SlideTransition>(
      find.descendant(of: prompt, matching: find.byType(SlideTransition)).first,
    );
    final fade = tester.widget<FadeTransition>(
      find.descendant(of: prompt, matching: find.byType(FadeTransition)).first,
    );
    expect(slide.position.value, Offset.zero);
    expect(fade.opacity.value, 1);
    expect(played, 0);
  });

  testWidgets('880 hidden controls do not steal the skip pill focus', (
    tester,
  ) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    var skips = 0;
    await _mount(
      tester,
      child: PlayerPromptPlacement(
        child: SkipPill(
          label: 'تخطي المقدمة',
          focusNode: node,
          isTv: false,
          isCompact: true,
          controlsVisible: false,
          onPressed: () => skips++,
        ),
      ),
    );
    node.requestFocus();
    await tester.pumpAndSettle();
    expect(node.hasFocus, isFalse);
    await tester.tap(find.text('تخطي المقدمة'));
    expect(skips, 1);
  });

  testWidgets('881 narrow skip labels wrap within the safe viewport', (
    tester,
  ) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    var skips = 0;
    const label = 'تخطي الملخص والمقدمة الطويلة';
    await _mount(
      tester,
      size: const Size(320, 350),
      insets: const EdgeInsets.only(left: 48, right: 24),
      scale: 2,
      child: PlayerPromptPlacement(
        child: SkipPill(
          label: label,
          focusNode: node,
          isTv: false,
          isCompact: true,
          controlsVisible: true,
          onPressed: () => skips++,
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    final rect = tester.getRect(find.byType(SkipPill));
    expect(rect.left, greaterThanOrEqualTo(48));
    expect(rect.right, lessThanOrEqualTo(296));
    await tester.tap(find.text(label));
    expect(skips, 1);
  });

  testWidgets('882 skip pill qualifies as a 48-point touch action', (
    tester,
  ) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    await _mount(
      tester,
      child: PlayerPromptPlacement(
        child: SkipPill(
          label: 'تخطي المقدمة',
          focusNode: node,
          isTv: false,
          isCompact: true,
          controlsVisible: true,
          onPressed: () {},
        ),
      ),
    );
    expect(
      tester.getSize(find.byType(SkipPill)).height,
      greaterThanOrEqualTo(48),
    );
  });

  testWidgets('883 next prompt still plays from its compact card body', (
    tester,
  ) async {
    var played = 0;
    var dismissed = 0;
    await _mount(
      tester,
      child: _next(onPlay: () => played++, onDismiss: () => dismissed++),
    );
    await tester.tap(find.text(_caption));
    expect((played, dismissed), (1, 0));
  });

  testWidgets('884 TV skip still activates from the dedicated focus node', (
    tester,
  ) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    var skips = 0;
    await _mount(
      tester,
      size: const Size(1280, 800),
      child: PlayerPromptPlacement(
        child: SkipPill(
          label: 'تخطي المقدمة',
          focusNode: node,
          isTv: true,
          isCompact: false,
          controlsVisible: true,
          onPressed: () => skips++,
        ),
      ),
    );
    expect(node.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(skips, 1);
  });
  testWidgets(
    '920 short accessible prompt prioritizes story choices over artwork',
    (tester) async {
      var jumped = 0;
      await _mount(
        tester,
        size: const Size(760, 340),
        scale: 1.7,
        insets: const EdgeInsets.fromLTRB(48, 12, 48, 20),
        child: _next(onSkip: () => jumped++),
      );
      final story = find.textContaining(_story);
      expect(story.hitTestable(), findsOneWidget);
      await tester.tap(story);
      await tester.pumpAndSettle();
      expect(jumped, 1);
    },
  );
  testWidgets('922 a canceled source choice does not disable Play Now', (
    tester,
  ) async {
    final pending = Completer<void>();
    var choices = 0;
    await _mount(
      tester,
      child: _next(
        onPlay: () {
          choices++;
          return pending.future;
        },
      ),
    );
    final prompt = find.text(_caption);
    await tester.tap(prompt);
    await tester.pump();
    expect(choices, 1);
    pending.complete();
    await tester.pumpAndSettle();
    await tester.tap(prompt);
    await tester.pumpAndSettle();
    expect(choices, 2);
  });
  for (final (id, primary, foreground) in [
    (929, const Color(0xFFFFCF47), Colors.black),
    (930, const Color(0xFF223046), Colors.white),
  ]) {
    testWidgets('$id TV play button uses readable theme foreground', (
      tester,
    ) async {
      await _mount(
        tester,
        size: const Size(1280, 800),
        scheme: ColorScheme.dark(primary: primary, onPrimary: foreground),
        child: _next(isTv: true),
      );
      final l10n = AppLocalizations.of(
        tester.element(find.byType(NextEpisodeOverlay)),
      )!;
      final color = tester.widget<Text>(find.text(l10n.playNow)).style!.color!;
      final a = color.computeLuminance();
      final b = primary.computeLuminance();
      final ratio = a > b ? (a + .05) / (b + .05) : (b + .05) / (a + .05);
      debugPrint('PLAYER_NEXT_CONTRAST cycle=$id ratio=$ratio');
      expect(ratio, greaterThanOrEqualTo(4.5));
      expect(color, foreground);
    });
  }

  testWidgets('931 next action does not grow on TV focus with reduced motion', (
    tester,
  ) async {
    await _mount(
      tester,
      size: const Size(1280, 800),
      reduceMotion: true,
      child: _next(isTv: true),
    );
    final l10n = AppLocalizations.of(
      tester.element(find.byType(NextEpisodeOverlay)),
    )!;
    final label = find.text(l10n.playNow);
    Focus.of(tester.element(label)).requestFocus();
    await tester.pumpAndSettle();
    final scale = find.ancestor(
      of: label,
      matching: find.byType(AnimatedScale),
    );
    final animation = tester.widget<AnimatedScale>(scale.first);
    expect(animation.scale, 1);
    expect(animation.duration, Duration.zero);
  });

  testWidgets('932 focused cancel glyph respects reduced motion', (
    tester,
  ) async {
    await _mount(
      tester,
      size: const Size(1280, 800),
      reduceMotion: true,
      child: _next(isTv: true),
    );
    final label = find.text(
      MaterialLocalizations.of(tester.element(find.byType(NextEpisodeOverlay)))
          .closeButtonTooltip,
    );
    Focus.of(tester.element(label)).requestFocus();
    await tester.pumpAndSettle();
    final animation = tester.widget<AnimatedRotation>(
      find.descendant(
        of: find.byType(NextEpisodeOverlay),
        matching: find.byType(AnimatedRotation),
      ),
    );
    expect(animation.turns, 0);
    expect(animation.duration, Duration.zero);
  });

  testWidgets('933 metadata-rich compact card scrolls to the story action', (
    tester,
  ) async {
    var jumped = 0;
    await _mount(
      tester,
      size: const Size(760, 340),
      scale: 2,
      insets: const EdgeInsets.fromLTRB(48, 12, 48, 20),
      child: _next(metadata: true, onSkip: () => jumped++),
    );
    final scroll = find.descendant(
      of: find.byType(NextEpisodeOverlay),
      matching: find.byType(Scrollable),
    );
    final bar = tester.widget<Scrollbar>(find.byType(Scrollbar));
    expect(bar.thumbVisibility, isTrue);
    await tester.drag(scroll, const Offset(0, -180));
    await tester.pumpAndSettle();
    final action = find.textContaining(_story);
    expect(action.hitTestable(), findsOneWidget);
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(jumped, 1);
  });

  testWidgets('939 bounded iOS prompt paints its scrollbar at card edge', (
    tester,
  ) async {
    await _mount(
      tester,
      size: const Size(760, 340),
      scale: 2,
      insets: const EdgeInsets.fromLTRB(48, 12, 48, 20),
      child: _next(metadata: true, onSkip: () {}),
    );
    final scrollbarPaint = find.descendant(
      of: find.byType(NextEpisodeOverlay),
      matching: find.byWidgetPredicate(
        (w) => w is CustomPaint && w.foregroundPainter is ScrollbarPainter,
      ),
    );
    expect(scrollbarPaint, findsOneWidget);
    final painter = tester.widget<CustomPaint>(scrollbarPaint).foregroundPainter
        as ScrollbarPainter;
    expect(painter.padding, EdgeInsets.zero);
    final viewport = tester.getRect(scrollbarPaint);
    expect(viewport.left, greaterThanOrEqualTo(48));
    expect(viewport.right, lessThanOrEqualTo(760 - 48));
  });

  testWidgets('940 Arabic prompt title uses the right content edge', (
    tester,
  ) async {
    const title = 'عودة البطل';
    await _mount(
      tester,
      child: NextEpisodeOverlay(
        nextEpisodeTitle: title,
        onPlayNext: () {},
        onDismiss: () {},
        isPlaying: false,
      ),
    );
    final card = tester.getRect(find.byType(BackdropFilter));
    final titleBox = tester.getRect(find.text(title));
    expect(
      Directionality.of(tester.element(find.text(title))),
      TextDirection.ltr,
    );
    expect(card.right - titleBox.right, closeTo(12, .5));
  });

  testWidgets('942 Latin title keeps LTR glyph order inside Arabic player', (
    tester,
  ) async {
    const title = 'Arc 7: Dawn';
    await _mount(
      tester,
      child: NextEpisodeOverlay(
        nextEpisodeTitle: title,
        onPlayNext: () {},
        onDismiss: () {},
        isPlaying: false,
      ),
    );
    final titleFinder = find.text(title);
    expect(
      Localizations.localeOf(tester.element(titleFinder)),
      const Locale('ar'),
    );
    final paragraph = tester.renderObject<RenderParagraph>(titleFinder);
    expect(paragraph.textDirection, TextDirection.ltr);
    expect(paragraph.didExceedMaxLines, isFalse);
  });

  testWidgets('941 Arabic filler label precedes its action visually', (
    tester,
  ) async {
    var jumped = 0;
    await _mount(
      tester,
      child: NextEpisodeOverlay(
        nextEpisodeTitle: 'حلقة ٧',
        nextEpisodeIsFiller: true,
        skipFillerLabel: '٨',
        onSkipFiller: () => jumped++,
        onPlayNext: () {},
        onDismiss: () {},
        isPlaying: false,
      ),
    );
    final action = find.text('تخطي إلى ٨');
    final badge = tester.getRect(find.text('فلر'));
    expect(badge.left, greaterThan(tester.getRect(action).right));
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(jumped, 1);
  });
}

NextEpisodeOverlay _next({
  bool metadata = false,
  bool playing = false,
  bool isTv = false,
  FutureOr<void> Function()? onSkip,
  FutureOr<void> Function()? onPlay,
  VoidCallback? onDismiss,
}) => NextEpisodeOverlay(
  nextEpisodeTitle: _caption,
  animeTitle: metadata ? 'بلاك كلوفر' : null,
  nextEpisodeRating: metadata ? 8.7 : null,
  nextEpisodeRuntime: metadata ? 1440 : null,
  nextEpisodeDescription: metadata
      ? 'تعود الشخصيات لحسم مصير المعركة في مملكة سبيد في نهاية الموسم'
      : null,
  nextEpisodeIsFiller: onSkip != null,
  skipFillerLabel: onSkip == null ? null : _story,
  onSkipFiller: onSkip,
  onPlayNext: onPlay ?? () {},
  onDismiss: onDismiss ?? () {},
  isPlaying: playing,
  isTv: isTv,
);

Future<void> _mount(
  WidgetTester tester, {
  Size size = const Size(430, 780),
  double scale = 1,
  EdgeInsets insets = EdgeInsets.zero,
  bool reduceMotion = false,
  bool settle = true,
  ColorScheme? scheme,
  required Widget child,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(
        platform: TargetPlatform.iOS,
        brightness: Brightness.dark,
        colorScheme: scheme,
      ),
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(
            size: size,
            padding: insets,
            viewPadding: insets,
            textScaler: TextScaler.linear(scale),
            disableAnimations: reduceMotion,
          ),
          child: PlayerLtr(child: Stack(children: [child])),
        ),
      ),
    ),
  );
  if (settle) await tester.pumpAndSettle();
}
