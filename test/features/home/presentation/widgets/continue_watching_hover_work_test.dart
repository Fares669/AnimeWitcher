import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/playback_launcher.dart';
import 'package:animewitcher/features/home/presentation/widgets/continue_watching_card.dart';
import 'package:animewitcher/features/home/presentation/widgets/continue_watching_section.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:animewitcher/shared/widgets/cards_wrapper.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _stock = bool.fromEnvironment('CONTINUE_HOVER_WORK_BASELINE');
const _frame = ValueKey('continue-watching-hover-work-frame');
const _outside = Offset(40, 650);
const _cards = 3;

HistoryItem _history(int i, {int position = 20, String? episodeTitle}) => HistoryItem(
  item: MultimediaItem(
    title: 'مسلسل المتابعة $i',
    url: 'https://example.test/series/$i',
    posterUrl: '',
    contentType: MultimediaContentType.anime,
    provider: 'fixture.provider',
  ),
  position: position,
  duration: 100,
  lastEpisodeUrl: 'https://example.test/series/$i/episode/7',
  season: 1,
  episode: 7,
  episodeServerName: 'الحلقة 7',
  episodeTitle: episodeTitle ?? 'عنوان الحلقة $i',
  timestamp: i,
);

Finder _card(int i) => find.byWidgetPredicate(
  (widget) => widget is ContinueWatchingCard &&
      widget.historyItem.item.url == 'https://example.test/series/$i',
);
Finder _inside(int i, Finder matching) => find.descendant(of: _card(i), matching: matching);
Finder _tint(int i) => _inside(i, find.byWidgetPredicate((widget) => widget.runtimeType.toString() == '_HoverTint'));

class _Launch extends PlaybackLauncher {
  _Launch(super.ref);
  final opened = <HistoryItem>[];
  final flights = <CardFlight?>[];

  @override
  Future<void> playFromContinueWatching(
    BuildContext context,
    HistoryItem history, {
    BuildContext? ownerContext,
    bool Function()? canContinue,
  }) async {
    expect(context.mounted, isTrue);
    opened.add(history);
    flights.add(CardFlight.take());
  }
}

class _Mount {
  final items = ValueNotifier([for (var i = 0; i < _cards; i++) _history(i)]);
  late _Launch launch;

  Future<void> mount(WidgetTester t, {required bool reduceMotion}) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    final previousHighlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    t.view.physicalSize = const Size(1280, 720);
    t.view.devicePixelRatio = 1;
    addTearDown(() {
      items.dispose();
      t.view.reset();
      debugDefaultTargetPlatformOverride = previousPlatform;
      FocusManager.instance.highlightStrategy = previousHighlight;
    });

    // Mount the actual production Home rail, not a proxy MouseRegion or a
    // fake painter. A legal missing-artwork case supplies a deterministic
    // background on which the original hover tint is still readily visible.
    await t.pumpWidget(ProviderScope(
      overrides: [
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile(isDesktopOS: true)),
        playbackLauncherProvider.overrideWith((ref) => launch = _Launch(ref)),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null).copyWith(platform: TargetPlatform.linux),
        builder: (context, child) => RepaintBoundary(
          key: _frame,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: reduceMotion,
              navigationMode: NavigationMode.traditional,
            ),
            child: child!,
          ),
        ),
        home: Scaffold(body: ValueListenableBuilder<List<HistoryItem>>(
          valueListenable: items,
          builder: (_, rows, __) => ContinueWatchingSection(title: 'أكمل المشاهدة', items: rows),
        )),
      ),
    ));
    await t.pumpAndSettle();
    expect(find.byType(ContinueWatchingCard), findsNWidgets(_cards));
    for (var i = 0; i < _cards; i++) {
      expect(_card(i).hitTestable(), findsOneWidget);
      expect(_inside(i, find.byType(CardsWrapper)), findsOneWidget);
      expect(_inside(i, find.byType(LinearProgressIndicator)), findsOneWidget);
      expect(_tint(i), findsOneWidget);
    }
    expect(Directionality.of(t.element(_card(0))), TextDirection.rtl);
    expect(t.getRect(_card(0)).center.dx, greaterThan(t.getRect(_card(1)).center.dx));
  }
}

Future<String> _pixels(WidgetTester t) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  return (await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      return sha256.convert(bytes.buffer.asUint8List(
        bytes.offsetInBytes, bytes.lengthInBytes,
      )).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

class _Trace {
  _Trace(WidgetTester t)
    : cards = [for (var i = 0; i < _cards; i++) t.element(_card(i))],
      wrappers = [for (var i = 0; i < _cards; i++) t.element(_inside(i, find.byType(CardsWrapper)))],
      labels = [for (var i = 0; i < _cards; i++) _inside(i, find.byType(Text)).evaluate().toSet()],
      meters = [for (var i = 0; i < _cards; i++) t.element(_inside(i, find.byType(LinearProgressIndicator)))],
      tints = [for (var i = 0; i < _cards; i++) t.element(_tint(i))];

  final List<Element> cards;
  final List<Element> wrappers;
  final List<Set<Element>> labels;
  final List<Element> meters;
  final List<Element> tints;
  final samples = <(int, int, int, int, int)>[];

  Future<void> step(
    WidgetTester t, {
    required int changed,
    required Future<void> Function() action,
  }) async {
    final allLabels = {for (final set in labels) ...set};
    final labelCounts = <Element, int>{};
    var cardBuilds = 0, wrapperBuilds = 0, meterBuilds = 0, tintBuilds = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      if (cards.contains(element)) cardBuilds++;
      if (wrappers.contains(element)) wrapperBuilds++;
      if (meters.contains(element)) meterBuilds++;
      if (tints.contains(element)) tintBuilds++;
      if (allLabels.contains(element)) {
        labelCounts.update(element, (count) => count + 1, ifAbsent: () => 1);
      }
    };
    try {
      await action();
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    final labelBuilds = labelCounts.values.fold(0, (a, b) => a + b);
    samples.add((cardBuilds, labelBuilds, meterBuilds, wrapperBuilds, tintBuilds));
    expect(cardBuilds, _stock ? 1 : 0);
    expect(meterBuilds, _stock ? 1 : 0);
    expect(labelBuilds, _stock ? labels[changed].length : 0);
    expect(wrapperBuilds, 1); // The original outer hover scale remains live.
    expect(tintBuilds, 1); // Both versions retarget the very same tint.
    for (var i = 0; i < _cards; i++) {
      expect(t.element(_card(i)), same(cards[i]));
      expect(t.element(_inside(i, find.byType(CardsWrapper))), same(wrappers[i]));
      expect(_inside(i, find.byType(Text)).evaluate(), unorderedEquals(labels[i]));
      expect(t.element(_inside(i, find.byType(LinearProgressIndicator))), same(meters[i]));
      expect(t.element(_tint(i)), same(tints[i]));
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final readex = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      readex.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await readex.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  for (final reduceMotion in [false, true]) {
    testWidgets('Home continue watching hover leaves card content mounted (reduce motion=$reduceMotion)', (t) async {
      final h = _Mount();
      await h.mount(t, reduceMotion: reduceMotion);
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: _outside);
      var mouseAdded = true;
      addTearDown(() async {
        if (mouseAdded) await mouse.removePointer();
      });
      await t.pumpAndSettle();
      final warmFrames = <String>[await _pixels(t)];

      // The original CardsWrapper lazily introduces a ScaleTransition on
      // first hover, legitimately mounting its face. Witness that first
      // transition exactly before measuring later retained-card updates.
      for (var i = 0; i < _cards; i++) {
        await mouse.moveTo(t.getRect(_card(i)).center);
        await t.pump();
        await t.pump(const Duration(milliseconds: 80));
        if (i == 0) warmFrames.add(await _pixels(t));
        await t.pumpAndSettle();
        if (i == 0) warmFrames.add(await _pixels(t));
        await mouse.moveTo(_outside);
        await t.pumpAndSettle();
        if (i == 0) warmFrames.add(await _pixels(t));
      }
      expect(warmFrames[2], isNot(warmFrames.first));

      final focus = t.widget<Focus>(_inside(2, find.byType(Focus)).first).focusNode!;
      focus.requestFocus();
      await t.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus, same(focus));
      final focusFrames = <String>[await _pixels(t)];
      final trace = _Trace(t);
      final layout = [for (var i = 0; i < _cards; i++) t.getRect(_card(i))];

      // Real enter/exit events, including reversals before a 300ms fade
      // completes. Each step affects exactly one card. The other focused
      // card remains a live remote/keyboard target and must not rebuild.
      final steps = <(int, bool, int)>[
        (0, true, 80), (0, false, 100), (0, true, 60), (0, false, 320),
        (1, true, 100), (1, false, 60), (1, true, 320), (1, false, 320),
      ];
      for (final (index, enter, ms) in steps) {
        await trace.step(t, changed: index, action: () async {
          await mouse.moveTo(enter ? t.getRect(_card(index)).center : _outside);
          await t.pump();
          await t.pump(Duration(milliseconds: ms));
        });
        expect(FocusManager.instance.primaryFocus, same(focus));
        expect([for (var i = 0; i < _cards; i++) t.getRect(_card(i))], layout);
        focusFrames.add(await _pixels(t));
      }
      expect(focusFrames[1], isNot(focusFrames.first));
      expect(focusFrames[2], isNot(focusFrames[1]));

      // Replacing the live history while hovered still refreshes the real
      // progress and caption; the current card/tint remains mounted.
      await mouse.moveTo(t.getRect(_card(0)).center);
      await t.pumpAndSettle();
      final updated = _history(0, position: 75, episodeTitle: 'عنوان محدث للحلقة');
      h.items.value = [updated, ...h.items.value.skip(1)];
      await t.pumpAndSettle();
      expect(t.element(_card(0)), same(trace.cards[0]));
      expect(t.element(_tint(0)), same(trace.tints[0]));
      expect(_inside(0, find.text('عنوان محدث للحلقة')), findsOneWidget);
      expect(t.widget<LinearProgressIndicator>(_inside(0, find.byType(LinearProgressIndicator))).value, .75);
      expect(FocusManager.instance.primaryFocus, same(focus));
      focusFrames.add(await _pixels(t));

      debugPrint('CONTINUE_HOVER_WORK reduced=$reduceMotion card/label/meter/wrapper/tint=${trace.samples}');
      debugPrint('CONTINUE_HOVER_FIRST_FRAMES reduced=$reduceMotion ${warmFrames.join(",")}');
      debugPrint('CONTINUE_HOVER_RETAINED_FRAMES reduced=$reduceMotion ${focusFrames.join(",")}');

      // The actual rail's card callback must open the latest history, not a
      // value frozen by a hover-specific render path.
      await t.tapAt(t.getRect(_card(0)).center);
      await t.pumpAndSettle();
      expect(h.launch.opened, hasLength(1));
      expect(h.launch.opened.single, same(updated));
      expect(h.launch.flights.single, isNotNull);
      await mouse.removePointer();
      mouseAdded = false;
      await t.pumpAndSettle();
      // Unmount during an active transition too; the tint and its listenable
      // do not leave a ticker or notification after the card is disposed.
      final retiringMouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await retiringMouse.addPointer(location: _outside);
      var retiringAdded = true;
      addTearDown(() async {
        if (retiringAdded) await retiringMouse.removePointer();
      });
      await retiringMouse.moveTo(t.getRect(_card(1)).center);
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      await t.pumpWidget(const SizedBox.shrink());
      await retiringMouse.removePointer();
      retiringAdded = false;
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    });
  }
}
