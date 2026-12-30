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

const _stock = bool.fromEnvironment('STOCK_RESUME_SCRIM');
const _frame = ValueKey('continue-watching-scrim-work-frame');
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

const _probe = bool.fromEnvironment('AW_C35_SCRIM_PROBE');
Finder _scrim(int index) => _inside(index, find.byWidgetPredicate((w) => w is CustomPaint && w.painter?.runtimeType.toString() == '_ContinueWatchingScrimPainter'));
CustomPainter _painter(WidgetTester t, int index) => t.widget<CustomPaint>(_scrim(index)).painter!;
class _Work {
  final paints = <String>[];
  final shaders = <String>[];
}
Future<_Work> _measure(String stage, Future<void> Function() action) async {
  final result = _Work();
  final prior = debugPrint;
  debugPrint = (String? message, {int? wrapWidth}) {
    if (message != null && message.startsWith('C35_PROBE_PAINT ')) {
      result.paints.add(message.substring('C35_PROBE_PAINT '.length));
    } else if (message != null && message.startsWith('C35_PROBE_SHADER ')) {
      result.shaders.add(message.substring('C35_PROBE_SHADER '.length));
    } else {
      prior(message, wrapWidth: wrapWidth);
    }
  };
  try { await action(); } finally { debugPrint = prior; }
  debugPrint('C35_SCRIM_WORK $stage paints=${result.paints.length} shaders=${result.shaders.length} sizes=${result.paints.toSet().join("|")} shaderSizes=${result.shaders.toSet().join("|")}');
  return result;
}
Future<String> _frameHash(WidgetTester t, String stage) async {
  final hash = await _pixels(t);
  debugPrint('C35_SCRIM_FRAME $stage $hash');
  return hash;
}
void _unchangedWork(_Work work, {int minPaints = 1}) {
  if (!_probe) return;
  expect(work.paints.length, greaterThanOrEqualTo(minPaints), reason: 'measure actual repeated scrim paints');
  expect(work.shaders.length, _stock ? work.paints.length : 0, reason: 'same exact dimensions should reuse the existing shader');
}
void _changedWork(_Work work) {
  if (!_probe) return;
  expect(work.paints, isNotEmpty, reason: 'new actual geometry must paint');
  expect(work.shaders.length, _stock ? work.paints.length : 1, reason: 'one exact shader for the new size');
  expect(work.shaders.toSet(), work.paints.toSet());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final readex = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      readex.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await readex.load();
    final icons = FontLoader('MaterialIcons')..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });
  testWidgets('actual Home resume rail reuses its warmed scrim during mouse motion and history updates', (t) async {
    final h = _Mount();
    await h.mount(t, reduceMotion: false);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: _outside);
    try {
      await t.pumpAndSettle();
      // Warm the existing lazy scale face on every card before counting the
      // workload. The first mount is real work and shouldn't be suppressed.
      for (var i = 0; i < _cards; i++) {
        await mouse.moveTo(t.getRect(_card(i)).center);
        await t.pumpAndSettle();
        await mouse.moveTo(_outside);
        await t.pumpAndSettle();
      }
      final focus = t.widget<Focus>(_inside(2, find.byType(Focus)).first).focusNode!;
      focus.requestFocus();
      await t.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus, same(focus));
      final cards = [for (var i = 0; i < _cards; i++) t.element(_card(i))];
      final painters = [for (var i = 0; i < _cards; i++) _painter(t, i)];
      final sizes = [for (var i = 0; i < _cards; i++) t.getSize(_scrim(i))];
      final initial = await _frameHash(t, 'rail-rest');
      final warm = await _measure('rail-warm-hover', () async {
        for (final index in [0, 1, 0]) {
          for (final hover in [true, false]) {
            await mouse.moveTo(hover ? t.getRect(_card(index)).center : _outside);
            await t.pump();
            for (var tick = 0; tick < 20; tick++) {
              await t.pump(const Duration(milliseconds: 16));
              if (tick == 5 || tick == 19) {
                final hash = await _frameHash(t, 'rail-hover-$index-$hover-$tick');
                if (hover) expect(hash, isNot(initial));
              }
            }
            expect(FocusManager.instance.primaryFocus, same(focus));
            for (var i = 0; i < _cards; i++) {
              expect(t.element(_card(i)), same(cards[i]));
              expect(_painter(t, i), same(painters[i]));
              expect(t.getSize(_scrim(i)), sizes[i]);
            }
          }
        }
      });
      _unchangedWork(warm, minPaints: 20);
      await t.pumpAndSettle();
      expect(await _frameHash(t, 'rail-rest-return'), initial);

      await mouse.moveTo(t.getRect(_card(0)).center);
      await t.pumpAndSettle();
      final progress = _history(0, position: 75);
      final progressWork = await _measure('rail-progress', () async {
        h.items.value = [progress, ...h.items.value.skip(1)];
        await t.pumpAndSettle();
        expect(t.element(_card(0)), same(cards[0]));
        expect(t.getSize(_scrim(0)), sizes[0]);
        expect(_painter(t, 0), _stock ? isNot(same(painters[0])) : same(painters[0]));
        expect(t.widget<LinearProgressIndicator>(_inside(0, find.byType(LinearProgressIndicator))).value, .75);
        expect(FocusManager.instance.primaryFocus, same(focus));
        await _frameHash(t, 'rail-progress');
      });
      _unchangedWork(progressWork);
      final progressPainter = _painter(t, 0);
      final updated = _history(0, position: 75, episodeTitle: 'عنوان محدث للحلقة');
      final captionWork = await _measure('rail-caption', () async {
        h.items.value = [updated, ...h.items.value.skip(1)];
        await t.pumpAndSettle();
        expect(t.element(_card(0)), same(cards[0]));
        expect(t.getSize(_scrim(0)), sizes[0]);
        expect(_painter(t, 0), _stock ? isNot(same(progressPainter)) : same(progressPainter));
        expect(_inside(0, find.text('عنوان محدث للحلقة')), findsOneWidget);
        expect(FocusManager.instance.primaryFocus, same(focus));
        await _frameHash(t, 'rail-caption');
      });
      _unchangedWork(captionWork);
      await t.tapAt(t.getRect(_card(0)).center);
      await t.pumpAndSettle();
      expect(h.launch.opened, hasLength(1));
      expect(h.launch.opened.single, same(updated));
      expect(h.launch.flights.single, isNotNull);
      await mouse.moveTo(_outside);
      await t.pumpAndSettle();
      await mouse.moveTo(t.getRect(_card(1)).center);
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      expect(find.byType(ContinueWatchingCard), findsNothing);
      expect(t.takeException(), isNull);
    } finally {
      await mouse.removePointer();
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
    }
  });

  testWidgets('real resume card invalidates the shader only for exact changed geometry and fade', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1000, 720);
    addTearDown(t.view.reset);
    final style = ValueNotifier((width: 320.25, textScale: 1.0, large: false));
    final history = _history(0);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    var mouseAdded = false;
    try {
      await t.pumpWidget(ProviderScope(
        overrides: [deviceProfileProvider.overrideWith((_) async => const DeviceProfile(isDesktopOS: true))],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createDarkTheme(null).copyWith(platform: TargetPlatform.linux),
          builder: (_, child) => RepaintBoundary(key: _frame, child: child!),
          home: Scaffold(body: ValueListenableBuilder<({double width, double textScale, bool large})>(
            valueListenable: style,
            builder: (context, value, _) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(value.textScale)),
              child: Align(alignment: Alignment.topCenter, child: SizedBox(width: value.width, height: 280,
                child: ContinueWatchingCard(historyItem: history, width: value.width, isLarge: value.large),
              )),
            ),
          )),
        ),
      ));
      await t.pumpAndSettle();
      expect(_card(0), findsOneWidget);
      final ownCard = t.element(_card(0));
      final initialPainter = _painter(t, 0);
      final initialSize = t.getSize(_scrim(0));
      final initial = await _frameHash(t, 'geometry-initial');
      final widthWork = await _measure('geometry-width', () async {
        style.value = (width: 352.75, textScale: 1.0, large: false);
        await t.pumpAndSettle();
        expect(t.element(_card(0)), same(ownCard));
        expect(_painter(t, 0), _stock ? isNot(same(initialPainter)) : same(initialPainter));
        expect(t.getSize(_scrim(0)).width, greaterThan(initialSize.width));
        expect(t.getSize(_scrim(0)).height, initialSize.height);
        expect(await _frameHash(t, 'geometry-width'), isNot(initial));
      });
      _changedWork(widthWork);
      final widthPainter = _painter(t, 0);
      final widthSize = t.getSize(_scrim(0));
      final scaleWork = await _measure('geometry-textscale', () async {
        style.value = (width: 352.75, textScale: 1.65, large: false);
        await t.pumpAndSettle();
        expect(t.element(_card(0)), same(ownCard));
        expect(_painter(t, 0), _stock ? isNot(same(widthPainter)) : same(widthPainter));
        expect(t.getSize(_scrim(0)).width, widthSize.width);
        expect(t.getSize(_scrim(0)).height, greaterThan(widthSize.height));
        await _frameHash(t, 'geometry-textscale');
      });
      _changedWork(scaleWork);
      final scalePainter = _painter(t, 0);
      final scaleSize = t.getSize(_scrim(0));
      final fadeWork = await _measure('geometry-fade-height', () async {
        style.value = (width: 352.75, textScale: 1.65, large: true);
        await t.pumpAndSettle();
        expect(t.element(_card(0)), same(ownCard));
        expect(_painter(t, 0), isNot(same(scalePainter)));
        expect(t.getSize(_scrim(0)).width, scaleSize.width);
        expect(t.getSize(_scrim(0)).height - scaleSize.height, closeTo(16, .01));
        await _frameHash(t, 'geometry-fade-height');
      });
      _changedWork(fadeWork);
      final fadePainter = _painter(t, 0);
      final fadeSize = t.getSize(_scrim(0));
      final dprWork = await _measure('geometry-dpr', () async {
        t.view
          ..devicePixelRatio = 1.5
          ..physicalSize = const Size(1500, 1080);
        await t.pumpAndSettle();
        expect(t.element(_card(0)), same(ownCard));
        expect(t.getSize(_scrim(0)), fadeSize);
        if (!_stock) expect(_painter(t, 0), same(fadePainter));
        await _frameHash(t, 'geometry-fractional-dpr');
      });
      if (_probe) expect(dprWork.shaders.length, _stock ? dprWork.paints.length : 0);
      await mouse.addPointer(location: _outside);
      mouseAdded = true;
      await t.pumpAndSettle();
      await mouse.moveTo(t.getRect(_card(0)).center);
      await t.pumpAndSettle();
      await mouse.moveTo(_outside);
      await t.pumpAndSettle();
      final warmPainter = _painter(t, 0);
      final resized = await _measure('geometry-warm-hover', () async {
        await mouse.moveTo(t.getRect(_card(0)).center);
        await t.pump();
        for (var i = 0; i < 20; i++) {
          await t.pump(const Duration(milliseconds: 16));
          if (i == 5 || i == 19) await _frameHash(t, 'geometry-hover-$i');
        }
        expect(t.getSize(_scrim(0)), fadeSize);
        expect(_painter(t, 0), same(warmPainter));
      });
      _unchangedWork(resized, minPaints: 10);
      expect(t.takeException(), isNull);
    } finally {
      if (mouseAdded) await mouse.removePointer();
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      style.dispose();
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
