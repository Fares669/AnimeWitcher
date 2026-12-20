import 'dart:async';
import 'dart:ui' show PointerDeviceKind, SemanticsAction;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/player_platform_service.dart';
import 'package:animewitcher/features/player/presentation/widgets/animewitcher_player_controls.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_settings_panel.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/source_picker_skeleton.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as mk;

class _Settings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();

  void setKeyHints(bool visible) {
    state = AsyncData(
      (state.asData?.value ?? const PlayerSettings()).copyWith(
        showKeyHints: visible,
      ),
    );
  }
}

class _Controller extends PlayerController {
  _Controller(this.active);

  final StreamResult active;
  final catalog = Completer<List<StreamResult>>();
  final switched = <StreamResult>[];
  int fetches = 0;

  @override
  PlayerState build() => PlayerState(
    currentStream: active,
    uiPhase: const PlaybackUiPhase(kind: PlaybackUiPhaseKind.idle),
  );

  void publishTitle(String title) => state = state.copyWith(playerTitle: title);

  void publishSource(StreamResult source) =>
      state = state.copyWith(currentStream: source);

  @override
  Future<List<StreamResult>> episodeSources() {
    fetches++;
    return catalog.future;
  }

  @override
  Future<bool> switchToSource(StreamResult source) async {
    switched.add(source);
    state = state.copyWith(currentStream: source);
    return true;
  }

  @override
  Future<double> getVolumeLevel() async => .25;
}

class _Media extends mk.PlatformPlayer {
  _Media() : super(configuration: const mk.PlayerConfiguration()) {
    state = state.copyWith(playing: true, duration: const Duration(minutes: 5));
  }
}

StreamResult _mirror(int i, int quality) => StreamResult(
  url: 'https://quality-fixture.invalid/mirror/$i',
  source: 'Mirror-${i.toString().padLeft(2, '0')} (عربي مترجم)',
  quality: '${quality}p',
);

final _panel = find.byType(PlayerSettingsPanel);
Finder _inside(Finder matching) =>
    find.descendant(of: _panel, matching: matching);
Finder _mode(String mode) =>
    _inside(find.byKey(ValueKey('player-source-mode-$mode')));
Finder _row(String label) => _inside(find.text(label));
Finder get _scroll => _inside(find.byType(Scrollable));

typedef _MaterializedRow = ({
  Element inkElement,
  InkWell inkConfig,
  RenderParagraph paragraph,
});

Map<String, _MaterializedRow> _materializedRows(
  WidgetTester tester,
  Iterable<String> labels,
) => {for (final label in labels) label: _materializedRow(tester, label)};

_MaterializedRow _materializedRow(WidgetTester tester, String label) {
  final leaf = tester.element(_row(label));
  Element? ink;
  leaf.visitAncestorElements((element) {
    if (element.widget is! InkWell) return true;
    ink = element;
    return false;
  });
  final inkElement = ink!;
  final paragraph = tester.renderObject<RenderParagraph>(_row(label));
  expect(inkElement.mounted, isTrue);
  expect(paragraph.attached && paragraph.hasSize, isTrue);
  expect(paragraph.debugNeedsLayout || paragraph.size.isEmpty, isFalse);
  expect((inkElement.widget as InkWell).onTap, isNotNull);
  return (
    inkElement: inkElement,
    inkConfig: inkElement.widget as InkWell,
    paragraph: paragraph,
  );
}

FocusNode _focus(WidgetTester tester, String label) =>
    Focus.of(tester.element(_row(label)));

double _offset(WidgetTester tester) =>
    tester.state<ScrollableState>(_scroll).position.pixels;

Future<void> _wheel(WidgetTester tester, double distance) async {
  final mouse = TestPointer(40, PointerDeviceKind.mouse);
  await tester.sendEventToBinding(mouse.hover(tester.getCenter(_scroll)));
  await tester.sendEventToBinding(mouse.scroll(Offset(0, distance)));
  await tester.pumpAndSettle();
}

Map<String, Text> _renderedRows(WidgetTester tester, String prefix) => {
  for (final txt in tester.widgetList<Text>(_inside(find.byType(Text))))
    if (txt.data?.startsWith(prefix) ?? false) txt.data!: txt,
};

List<String> _viewportRows(WidgetTester tester, Iterable<String> labels) {
  final viewport = tester.getRect(_scroll);
  return [
    for (final label in labels)
      if (tester.getRect(_row(label)).overlaps(viewport)) label,
  ];
}

Future<void> _open(
  WidgetTester tester,
  _Controller controller,
  _Settings settings,
  String label,
) async {
  await tester.binding.setSurfaceSize(const Size(1280, 800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final messenger = tester.binding.defaultBinaryMessenger;
  for (final channel in const [
    MethodChannel('com.yosemiteyss.flutter_volume_controller/method'),
    MethodChannel('com.yosemiteyss.flutter_volume_controller/event'),
  ]) {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }
  final media = mk.Player(platformPlayer: _Media());
  addTearDown(media.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        playerControllerProvider.overrideWith(() => controller),
        playerSettingsProvider.overrideWith(() => settings),
      ],
      child: MaterialApp(
        theme: ThemeData.dark(),
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: PlayerLtr(
            child: Shortcuts(
              shortcuts: const <ShortcutActivator, Intent>{
                SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
              },
              child: AnimeWitcherPlayerControls(
                player: media,
                platformService: PlayerPlatformService(nativePip: false),
                title: 'اختبار المشغّل',
                onBackPointer: () {},
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tapAt(const Offset(250, 350));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('playerSettingsButton')));
  await tester.pumpAndSettle();
  expect(_panel, findsOneWidget);
  await tester.tap(_row(label));
  await tester.pump();
  expect(_inside(find.byType(SourcePickerSkeletonGroup)), findsWidgets);
  expect(controller.fetches, 1);
}

void main() {
  testWidgets(
    'completed quality rows stay identical through actual player title updates',
    (tester) async {
      const sections = [1440, 1080, 720, 480];
      final mirrors = [
        for (var section = 0; section < sections.length; section++)
          for (var i = 0; i < 8; i++)
            _mirror(section * 8 + i + 1, sections[section]),
      ];
      final dubbed = [
        for (var i = 1; i <= 3; i++)
          StreamResult(
            url: 'https://quality-fixture.invalid/dub/$i',
            source: 'Dub-$i (عربي مدبلج)',
            quality: '720p',
          ),
      ];
      final controller = _Controller(mirrors.first);
      final settings = _Settings();
      final semantics = tester.ensureSemantics();
      try {
        await _open(tester, controller, settings, '1440p · Mirror-01');
        settings.setKeyHints(false);
        controller.publishSource(mirrors[1]);
        await tester.pump();
        expect(_inside(find.byType(SourcePickerSkeletonGroup)), findsWidgets);
        expect(controller.fetches, 1);

        // Input sections are reversed; mirrors keep their within-section order.
        controller.catalog.complete([
          ...mirrors.skip(24),
          ...mirrors.skip(16).take(8),
          ...mirrors.skip(8).take(8),
          ...mirrors.take(8),
          ...dubbed,
        ]);
        await tester.pumpAndSettle();

        final initial = _renderedRows(tester, 'Mirror-');
        final initialViewport = _viewportRows(tester, initial.keys);
        final attached = _materializedRows(tester, initial.keys);
        expect(attached.length, 32);
        expect(attached.values.map((row) => row.inkElement).toSet().length, 32);
        expect(attached.values.map((row) => row.paragraph).toSet().length, 32);
        expect(initial, hasLength(32));
        expect(
          initial.keys,
          mirrors.map((source) => source.source.split(' ').first),
        );
        // The active source changed while fetching. Only playback now,
        // not the old fetch-start value, owns the selected marker.
        final scope = ProviderScope.containerOf(
          tester.element(_panel),
          listen: false,
        );
        expect(
          scope.read(playerControllerProvider).currentStream,
          same(mirrors[1]),
        );
        expect(initial['Mirror-01']!.style!.fontWeight, FontWeight.w500);
        expect(initial['Mirror-02']!.style!.fontWeight, FontWeight.w700);
        final firstSemantics = tester
            .getSemantics(_row('Mirror-01'))
            .getSemanticsData();
        expect(firstSemantics.label, contains('Mirror-01'));
        expect(firstSemantics.hasAction(SemanticsAction.tap), isTrue);
        expect(initialViewport.first, 'Mirror-01');
        expect(initialViewport.length, inInclusiveRange(4, 9));
        expect(_row('Mirror-32').hitTestable(), findsNothing);
        expect(_row('1440p'), findsOneWidget);
        expect(_row('1080p'), findsOneWidget);
        expect(_row('720p'), findsOneWidget);
        expect(_row('480p'), findsOneWidget);
        expect(_mode('subtitles'), findsOneWidget);
        expect(
          Directionality.of(tester.element(_row('Mirror-01'))),
          TextDirection.rtl,
        );

        var previous = attached;
        var clippedReplacements = 0;
        var visibleReplacements = 0;
        for (var i = 0; i < 4; i++) {
          controller.publishTitle('Playback episode title $i');
          await tester.pump();
          final current = _materializedRows(
            tester,
            _renderedRows(tester, 'Mirror-').keys,
          );
          expect(current.keys, orderedEquals(previous.keys));
          expect(_viewportRows(tester, current.keys), initialViewport);
          for (final key in current.keys) {
            expect(
              identical(current[key]!.inkElement, previous[key]!.inkElement),
              isTrue,
            );
            expect(
              identical(current[key]!.paragraph, previous[key]!.paragraph),
              isTrue,
            );
            if (!identical(current[key]!.inkConfig, previous[key]!.inkConfig)) {
              if (initialViewport.contains(key)) {
                visibleReplacements++;
              } else {
                clippedReplacements++;
              }
            }
          }
          previous = current;
        }
        expect(find.text('Playback episode title 3'), findsOneWidget);
        expect(clippedReplacements, 0);
        expect(visibleReplacements, 0);

        await tester.tap(_mode('dubbed'));
        await tester.pumpAndSettle();
        expect(_renderedRows(tester, 'Mirror-'), isEmpty);
        final small = _materializedRows(
          tester,
          _renderedRows(tester, 'Dub-').keys,
        );
        expect(small.keys, ['Dub-1', 'Dub-2', 'Dub-3']);
        controller.publishTitle('Playback episode title with three choices');
        await tester.pump();
        final smallRefresh = _materializedRows(
          tester,
          _renderedRows(tester, 'Dub-').keys,
        );
        expect(smallRefresh.keys, small.keys);
        for (final key in small.keys) {
          expect(smallRefresh[key]!.inkConfig, same(small[key]!.inkConfig));
        }
        await tester.tap(_row('Dub-2').hitTestable());
        await tester.pumpAndSettle();
        expect(controller.switched, [same(dubbed[1])]);
        expect(_row('720p · Dub-2'), findsOneWidget);
        await tester.tap(_row('720p · Dub-2'));
        await tester.pumpAndSettle();
        expect(_mode('subtitles'), findsOneWidget);
        await tester.tap(_mode('subtitles'));
        await tester.pumpAndSettle();
        expect(controller.fetches, 1);
        expect(
          _viewportRows(tester, _renderedRows(tester, 'Mirror-').keys),
          initialViewport,
        );

        _focus(tester, 'Mirror-01').requestFocus();
        await tester.pumpAndSettle();
        expect(_focus(tester, 'Mirror-01').hasFocus, isTrue);
        final focusOrder = ['Mirror-01'];
        for (var index = 2; index <= initialViewport.length + 2; index++) {
          final next = 'Mirror-${index.toString().padLeft(2, '0')}';
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
          expect(_focus(tester, next).hasFocus, isTrue);
          focusOrder.add(next);
        }
        final keyboardOffset = _offset(tester);
        expect(keyboardOffset, greaterThan(0));
        final focused = FocusManager.instance.primaryFocus;
        controller.publishSource(mirrors[2]);
        settings.setKeyHints(true);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus, same(focused));
        expect(_offset(tester), keyboardOffset);

        await _wheel(tester, 120);
        expect(_offset(tester), greaterThan(keyboardOffset));
        final last = _row('Mirror-32');
        var scrolls = 0;
        while (last.hitTestable().evaluate().isEmpty && scrolls++ < 15) {
          await tester.drag(_scroll, const Offset(0, -180));
          await tester.pumpAndSettle();
        }
        expect(scrolls, greaterThan(0));
        expect(last.hitTestable(), findsOneWidget);
        expect(_row('Mirror-01').hitTestable(), findsNothing);
        _focus(tester, 'Mirror-32').requestFocus();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(controller.switched, [same(dubbed[1]), same(mirrors.last)]);
        expect(_row('480p · Mirror-32'), findsOneWidget);
        expect(controller.fetches, 1);
        expect(tester.takeException(), isNull);
        debugPrint(
          'PLAYER_QUALITY_RETAIN rows=${initial.length} visible=${initialViewport.length} '
          'clipped=${initial.length - initialViewport.length} clippedReplacements=$clippedReplacements visibleReplacements=$visibleReplacements '
          'fetches=${controller.fetches} sections=${sections.length} filtered=3 smallStable=1 '
          'attachedInk=${attached.length} laidParagraphs=${attached.length} '
          'keyboardSteps=${focusOrder.length} wheel=1 touch=1 farKeyboardSelect=1',
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      } finally {
        semantics.dispose();
      }
    },
  );
}
