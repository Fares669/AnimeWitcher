import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/stream_source_prefetch.dart';
import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/player_gesture_handler.dart';
import 'package:animewitcher/features/player/presentation/player_platform_service.dart';
import 'package:animewitcher/features/player/presentation/widgets/animewitcher_player_controls.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_stream_widgets.dart'
    show PlayerVolumeControl;
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/details/presentation/source_picker.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_settings_panel.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
// Match the compatibility Material API used by PlayerSettingsPanel.
// ignore: deprecated_member_use
import 'package:animewitcher/shared/widgets/source_picker_skeleton.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart' as mk;

part 'player_quality_surface_cases.dart';
part 'player_settings_focus_cases.dart';
part 'player_source_journey_cases.dart';
part 'player_window_controls_cases.dart';
part 'player_server_icon_spacing_cases.dart';

void main() {
  _registerGearFocusCases();
  group('quality server spacing', _registerServerIconSpacing);
  group('quality journey', _registerQualityJourneys);
  _addSourceProjectionTest();
  _addPlayerRouteTest();
  _addNativeQualityTests();
  testWidgets('portrait settings keep rounded corners while scrolling', (
    tester,
  ) async {
    Anime4kMode? chosenMode;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 300,
              height: 140,
              child: PlayerSettingsPanel(
                scrollInsidePanel: true,
                showAnime4k: true,
                anime4kMode: Anime4kMode.a,
                onAnime4kMode: (mode) => chosenMode = mode,
                showResize: false,
                resizeIndex: 0,
                resizeLabels: const [],
                onResize: (_) {},
                showSpeed: true,
                speed: 1,
                maxSpeed: 3,
                onSpeed: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final surface = find.descendant(
      of: find.byType(PlayerSettingsPanel),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Container && widget.clipBehavior == Clip.antiAlias,
      ),
    );
    final off = find.text('إيقاف');
    expect(tester.getSize(surface).height, 140);
    expect(
      (tester.widget<Container>(surface).decoration as BoxDecoration)
          .borderRadius,
      BorderRadius.circular(14),
    );
    expect(off.hitTestable(), findsNothing);
    await tester.ensureVisible(off);
    await tester.pumpAndSettle();
    await tester.tap(off);
    expect(chosenMode, Anime4kMode.off);
    expect(tester.getSize(surface).height, 140);
  });

  for (final (id, input) in [
    (924, const Color(0xFF223046)),
    (925, const Color(0xFFFFCF47)),
  ]) {
    testWidgets('$id player accent remains readable on fixed dark surface', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(colorScheme: ColorScheme.light(primary: input)),
          home: Scaffold(
            body: PlayerSettingsPanel(
              showAnime4k: true,
              anime4kMode: Anime4kMode.a,
              onAnime4kMode: (_) {},
              showResize: false,
              resizeIndex: 0,
              resizeLabels: const [],
              onResize: (_) {},
              showSpeed: false,
              speed: 1,
              maxSpeed: 3,
              onSpeed: (_) {},
            ),
          ),
        ),
      );
      const surface = Color(0xff252523);
      final active = tester.widget<Text>(find.text('الصورة')).style!.color!;
      final ratio =
          (active.computeLuminance() + .05) /
          (surface.computeLuminance() + .05);
      debugPrint('PLAYER_DARK_ACCENT cycle=$id ratio=$ratio');
      expect(ratio, greaterThanOrEqualTo(4.5));
      if (id == 925) expect(active, input);
    });
  }

  testWidgets('player picker shows only available language and sub/dub modes', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: Center(
            child: PlayerSettingsPanel(
              showAnime4k: false,
              anime4kMode: Anime4kMode.off,
              onAnime4kMode: (_) {},
              showResize: false,
              resizeIndex: 0,
              resizeLabels: const <String>['Fit'],
              onResize: (_) {},
              showSpeed: false,
              speed: 1,
              maxSpeed: 2,
              onSpeed: (_) {},
              qualityLabel: '1080p · PD',
              loadQualityChoices: () async => <PlayerPanelChoice>[
                PlayerPanelChoice(
                  label: 'PD',
                  sectionLabel: '1080p',
                  selected: true,
                  language: StreamSourceLanguage.arabic,
                  audioType: StreamSourceAudioType.subtitles,
                  onTap: () {},
                ),
                PlayerPanelChoice(
                  label: 'MF',
                  sectionLabel: '720p',
                  selected: false,
                  language: StreamSourceLanguage.arabic,
                  audioType: StreamSourceAudioType.dubbed,
                  onTap: () {},
                ),
                PlayerPanelChoice(
                  label: 'ST',
                  sectionLabel: '480p',
                  selected: false,
                  language: StreamSourceLanguage.english,
                  audioType: StreamSourceAudioType.subtitles,
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('1080p · PD'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('player-source-language-arabic')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('player-source-language-english')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('player-source-mode-subtitles')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('player-source-mode-dubbed')),
      findsOneWidget,
    );
    expect(find.text('PD'), findsOneWidget);
    expect(find.text('MF'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('player-source-mode-dubbed')));
    await tester.pumpAndSettle();
    expect(find.text('MF'), findsOneWidget);
    expect(find.text('PD'), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey('player-source-language-english')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('player-source-mode-dubbed')),
      findsNothing,
    );
    expect(find.text('ST'), findsOneWidget);
    expect(find.text('MF'), findsNothing);
  });

  testWidgets('quality choices are grouped under quality headers', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: Directionality(
            textDirection: TextDirection.rtl,
            child: Center(
              child: PlayerSettingsPanel(
                showAnime4k: false,
                anime4kMode: Anime4kMode.off,
                onAnime4kMode: (_) {},
                showResize: false,
                resizeIndex: 0,
                resizeLabels: const <String>['Fit'],
                onResize: (_) {},
                showSpeed: false,
                speed: 1,
                maxSpeed: 2,
                onSpeed: (_) {},
                qualityLabel: '1080p · PD',
                loadQualityChoices: () async => <PlayerPanelChoice>[
                  PlayerPanelChoice(
                    label: 'PD',
                    sectionLabel: '1080p',
                    selected: true,
                    onTap: () {},
                  ),
                  PlayerPanelChoice(
                    label: 'MF2',
                    sectionLabel: '1080p',
                    selected: false,
                    onTap: () {},
                  ),
                  PlayerPanelChoice(
                    label: 'PD',
                    sectionLabel: '720p',
                    selected: false,
                    onTap: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('1080p · PD'));
    await tester.pumpAndSettle();

    expect(find.text('1080p'), findsOneWidget);
    expect(find.text('720p'), findsOneWidget);
    expect(find.text('MF2'), findsOneWidget);
    expect(find.byIcon(Icons.play_circle_outline_rounded), findsNWidgets(3));
    expect(find.byIcon(Icons.check_rounded), findsNothing);
    // In RTL, English server names stay right-aligned next to the play icon
    // instead of drifting to the far-left edge of the panel.
    final mf2Rect = _paintedChoiceBounds(tester, find.text('MF2'));
    final playIcons = find
        .byIcon(Icons.play_circle_outline_rounded)
        .evaluate()
        .map((e) => tester.getRect(find.byWidget(e.widget)))
        .toList();
    final mf2Icon = playIcons.firstWhere(
      (rect) => (rect.center.dy - mf2Rect.center.dy).abs() < 12,
    );
    expect(mf2Icon.left - mf2Rect.right, inInclusiveRange(3.5, 6.5));
    expect(
      tester.widget<Text>(find.text('الجودة')).style?.color,
      AppTheme.darkWarmOnSurface,
    );
    expect(
      tester.widget<Text>(find.text('1080p')).style?.color,
      AppTheme.darkWarmOnSurface,
    );
    expect(
      tester.widget<Text>(find.text('MF2')).style?.color,
      AppTheme.darkWarmOnSurface,
    );
    final back = find.byIcon(Icons.chevron_left_rounded);
    expect(
      tester.getCenter(back).dx,
      lessThan(tester.getCenter(find.text('الجودة')).dx),
    );
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.text('1080p · PD'), findsOneWidget);
  });
  group('compact gear', _registerQualitySurfaces);
}

final class _CountedChoices extends ListBase<PlayerPanelChoice> {
  _CountedChoices(this._choices);

  final List<PlayerPanelChoice> _choices;
  int reads = 0;

  @override
  int get length => _choices.length;

  @override
  set length(int value) => throw UnsupportedError('one completed snapshot');

  @override
  PlayerPanelChoice operator [](int index) {
    reads++;
    return _choices[index];
  }

  @override
  void operator []=(int index, PlayerPanelChoice value) =>
      throw UnsupportedError('one completed snapshot');
}

Future<String> _panelPixels(WidgetTester tester, GlobalKey key) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final data = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return sha256
          .convert(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          )
          .toString();
    } finally {
      image.dispose();
    }
  }))!;
}

void _addSourceProjectionTest() {
  testWidgets('quality source snapshot is reused through rebuild and filtering', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final speed = ValueNotifier<double>(1.0);
    addTearDown(speed.dispose);
    var gate = Completer<List<PlayerPanelChoice>>();
    final selected = <String>[];
    final key = GlobalKey();
    var fetches = 0;
    PlayerPanelChoice choice(
      String label,
      StreamSourceLanguage? language,
      StreamSourceAudioType? mode, {
      bool isSelected = false,
      String quality = '720p',
    }) => PlayerPanelChoice(
      label: label,
      language: language,
      audioType: mode,
      selected: isSelected,
      sectionLabel: quality,
      onTap: () => selected.add(label),
    );
    const ar = StreamSourceLanguage.arabic;
    const en = StreamSourceLanguage.english;
    const unknown = StreamSourceLanguage.unknown;
    const subtitles = StreamSourceAudioType.subtitles;
    const dubbed = StreamSourceAudioType.dubbed;
    final choices = _CountedChoices([
      for (var i = 0; i < 12; i++) ...[
        choice('E-dub-$i', en, dubbed, isSelected: i == 0),
        choice('A-dub-$i', ar, dubbed, isSelected: i == 0),
        choice('E-sub-$i', en, subtitles),
        choice(
          'A-sub-$i',
          ar,
          subtitles,
          isSelected: i == 0,
          quality: i < 4 ? '1080p' : '720p',
        ),
      ],
      // Exercise the old ambiguity rules: a selected null-mode choice may
      // influence language selection but doesn't appear in a typed mode.
      choice('Hidden-format', ar, null, isSelected: true),
      choice('Unknown-mode', unknown, null),
      choice('Hidden-language', null, null, isSelected: true),
    ]);
    final Future<List<PlayerPanelChoice>> Function() load = () {
      fetches++;
      return gate.future;
    };
    final originalTheme = ThemeData.dark();

    await tester.pumpWidget(
      MaterialApp(
        theme: originalTheme,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Center(
            child: RepaintBoundary(
              key: key,
              child: Shortcuts(
                shortcuts: const <ShortcutActivator, Intent>{
                  SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
                },
                child: ValueListenableBuilder(
                  valueListenable: speed,
                  builder: (context, value, _) => value == 0
                      ? const SizedBox.shrink()
                      : PlayerSettingsPanel(
                          showAnime4k: false,
                          anime4kMode: Anime4kMode.off,
                          onAnime4kMode: (_) {},
                          showResize: false,
                          resizeIndex: 0,
                          resizeLabels: const ['Fit'],
                          onResize: (_) {},
                          showSpeed: true,
                          speed: value,
                          maxSpeed: 2,
                          onSpeed: (_) {},
                          qualityLabel: '1080p · Fixture',
                          loadQualityChoices: load,
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> tapKey(String suffix) async {
      await tester.tap(find.byKey(ValueKey('player-source-$suffix')));
      await tester.pumpAndSettle();
    }

    List<String?> labels(String startsWith) => tester
        .widgetList<Text>(
          find.byWidgetPredicate(
            (widget) =>
                widget is Text && widget.data?.startsWith(startsWith) == true,
          ),
        )
        .map((text) => text.data)
        .toList();

    Finder getBack() => find.descendant(
      of: find.byType(PlayerSettingsPanel),
      matching: find.byIcon(Icons.chevron_left_rounded),
    );

    await tester.tap(find.text('1080p · Fixture'));
    await tester.pump();
    expect(find.byType(SourcePickerSkeletonGroup), findsNWidgets(2));
    expect(fetches, 1);
    speed.value = 1.5;
    await tester.pump();
    expect(fetches, 1);
    gate.complete(choices);
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(labels('A-sub-'), [for (var i = 0; i < 12; i++) 'A-sub-$i']);
    expect(find.text('Hidden-format'), findsNothing);
    expect(find.text('Hidden-language'), findsNothing);
    final headers = [
      for (final text in tester.widgetList<Text>(find.byType(Text)))
        if (text.data == '1080p' || text.data == '720p') text.data,
    ];
    expect(headers, ['1080p', '720p']);
    final initialReads = choices.reads;
    expect(initialReads, choices.length);
    final first = await _panelPixels(tester, key);
    choices.reads = 0;

    for (var i = 0; i < 8; i++) {
      speed.value = i.isEven ? 1.25 : 1.75;
      await tester.pumpAndSettle();
    }
    final tickReads = choices.reads;
    final unchanged = await _panelPixels(tester, key);
    expect(unchanged, first);
    choices.reads = 0;

    await tapKey('mode-dubbed');
    expect(labels('A-dub-'), [for (var i = 0; i < 12; i++) 'A-dub-$i']);
    final arabicDub = await _panelPixels(tester, key);
    await tapKey('language-english');
    // English has only dub selected, defined by the loaded sources.
    expect(labels('E-dub-'), [for (var i = 0; i < 12; i++) 'E-dub-$i']);
    await tapKey('mode-subtitles');
    expect(labels('E-sub-'), [for (var i = 0; i < 12; i++) 'E-sub-$i']);
    final englishSub = await _panelPixels(tester, key);
    await tapKey('language-unknown');
    expect(find.text('Unknown-mode'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('player-source-mode-dubbed')),
      findsNothing,
    );
    final unknownImage = await _panelPixels(tester, key);
    await tapKey('language-english');
    await tapKey('mode-subtitles');
    final filterReads = choices.reads;

    await tester.tap(getBack());
    await tester.pumpAndSettle();
    expect(find.text('1080p · Fixture'), findsOneWidget);
    await tester.tap(find.text('1080p · Fixture'));
    await tester.pumpAndSettle();
    expect(fetches, 1);
    expect(labels('E-sub-'), [for (var i = 0; i < 12; i++) 'E-sub-$i']);
    final reopened = await _panelPixels(tester, key);
    expect(reopened, englishSub);
    final reentryReads = choices.reads - filterReads;

    final row = find.text('E-sub-0');
    Focus.of(tester.element(row)).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(selected, ['E-sub-0']);
    expect(find.text('1080p · Fixture'), findsOneWidget);
    expect(
      Directionality.of(tester.element(find.text('الجودة'))),
      TextDirection.rtl,
    );
    expect(fetches, 1);
    expect(tester.takeException(), isNull);

    debugPrint(
      'C22_PLAYER_SOURCES entries=${choices.length} initial=$initialReads '
      'ticks=$tickReads filters=$filterReads reentry=$reentryReads '
      'rgba=${[first, arabicDub, englishSub, unknownImage, reopened].join(',')}',
    );
    expect([tickReads, filterReads, reentryReads], [0, 0, 0]);

    // A new top-level panel owns a fresh fetch. A failure is not an empty
    // list, and returning from that sub-list does not retry behind the UI.
    speed.value = 0;
    await tester.pumpAndSettle();
    gate = Completer<List<PlayerPanelChoice>>();
    speed.value = 1;
    await tester.pumpAndSettle();
    await tester.tap(find.text('1080p · Fixture'));
    await tester.pump();
    expect(find.byType(SourcePickerSkeletonGroup), findsNWidgets(2));
    expect(fetches, 2);
    gate.completeError(StateError('offline source fixture'));
    await tester.pumpAndSettle();
    expect(find.text('تعذّر تحميل مصادر الحلقة'), findsOneWidget);
    expect(find.text('إعادة المحاولة'), findsOneWidget);
    expect(find.text('لا توجد مصادر أخرى لهذه الحلقة'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(selected, ['E-sub-0']);
    await tester.tap(getBack());
    await tester.pumpAndSettle();
    expect(find.text('1080p · Fixture'), findsOneWidget);
    expect(fetches, 2);
    expect(tester.takeException(), isNull);
  });
}

class _RouteSettings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();
}

class _CountedChoiceSource extends StreamResult {
  _CountedChoiceSource({
    required String url,
    required this.rawSource,
    required String quality,
  }) : rawQuality = quality,
       super(url: url, source: rawSource, quality: quality);

  final String rawSource;
  final String rawQuality;
  int reads = 0;
  int qualityReads = 0;

  @override
  String get quality {
    qualityReads++;
    return rawQuality;
  }

  @override
  String get source {
    reads++;
    return rawSource;
  }
}

class _RouteController extends PlayerController {
  _RouteController({this.initial = active});

  static const active = StreamResult(
    url: 'https://offline.test/play',
    source: 'PD (عربي مترجم)',
    quality: '1080p',
  );
  final StreamResult initial;
  var choices = Completer<List<StreamResult>>();
  final switched = <StreamResult>[];
  int reads = 0;

  @override
  PlayerState build() => PlayerState(
    currentStream: initial,
    uiPhase: const PlaybackUiPhase(kind: PlaybackUiPhaseKind.idle),
  );

  void reportTitle(String title) => state = state.copyWith(playerTitle: title);

  void reportSource(StreamResult source) =>
      state = state.copyWith(currentStream: source);

  void reportEpisode(String url) =>
      state = state.copyWith(activeEpisodeUrl: url);

  @override
  Future<List<StreamResult>> episodeSources() {
    reads++;
    return choices.future;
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

class _RouteMedia extends mk.PlatformPlayer {
  _RouteMedia() : super(configuration: const mk.PlayerConfiguration()) {
    state = state.copyWith(playing: true, duration: const Duration(minutes: 5));
  }
}

Future<void> _openPlayerQuality(
  WidgetTester tester,
  _RouteController controller, {
  bool openChoices = true,
  bool openGear = true,
  Size? viewport,
  ThemeData? theme,
  TransitionBuilder? overlay,
  ValueChanged<BoxFit>? onResize,
  Widget Function(Widget child)? wrapControls,
  PlayerSettingsNotifier Function()? settings,
}) async {
  await tester.binding.setSurfaceSize(viewport ?? const Size(1280, 800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final messenger = tester.binding.defaultBinaryMessenger;
  for (final channel in const [
    MethodChannel('com.yosemiteyss.flutter_volume_controller/method'),
    MethodChannel('com.yosemiteyss.flutter_volume_controller/event'),
  ]) {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }
  final media = mk.Player(platformPlayer: _RouteMedia());
  addTearDown(media.dispose);
  final controls = AnimeWitcherPlayerControls(
    player: media,
    platformService: PlayerPlatformService(nativePip: false),
    title: 'اختبار المشغّل',
    onBackPointer: () {},
    onResize: onResize,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        playerControllerProvider.overrideWith(() => controller),
        playerSettingsProvider.overrideWith(settings ?? _RouteSettings.new),
      ],
      child: MaterialApp(
        theme: theme ?? ThemeData.dark(),
        builder: overlay,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: PlayerLtr(child: wrapControls?.call(controls) ?? controls),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tapAt(
    viewport == null ? const Offset(250, 350) : viewport.center(Offset.zero),
  );
  await tester.pumpAndSettle();
  if (!openGear) return;
  await tester.tap(find.byKey(const ValueKey('playerSettingsButton')));
  await tester.pumpAndSettle();
  expect(find.byType(PlayerSettingsPanel), findsOneWidget);
  if (openChoices) {
    await tester.tap(find.text('1080p · PD'));
    await tester.pump();
  }
}

void _addPlayerRouteTest() {
  testWidgets('a failed source lookup in the real gear can be retried', (
    tester,
  ) async {
    final controller = _RouteController();
    await _openPlayerQuality(tester, controller);
    controller.choices.completeError(StateError('unavailable provider'));
    await tester.pumpAndSettle();
    expect(find.text('تعذّر تحميل مصادر الحلقة'), findsOneWidget);
    expect(find.text('لا توجد مصادر أخرى لهذه الحلقة'), findsNothing);
    final retry = find.widgetWithText(TextButton, 'إعادة المحاولة');
    expect(retry, findsOneWidget);
    expect(tester.getSize(retry).height, greaterThanOrEqualTo(48));

    controller.choices = Completer<List<StreamResult>>();
    controller.reportTitle('متابعة التشغيل');
    await tester.pump();
    expect(controller.reads, 1);
    await tester.tap(retry);
    await tester.pump();
    expect(retry, findsNothing);
    expect(find.byType(SourcePickerSkeletonGroup), findsNWidgets(2));
    expect(controller.reads, 2);

    const alternate = StreamResult(
      url: 'https://offline.test/alternate',
      source: 'MF (عربي مترجم)',
      quality: '720p',
    );
    controller.choices.complete([alternate]);
    await tester.pumpAndSettle();
    await tester.tap(find.text('MF'));
    await tester.pumpAndSettle();
    expect(controller.switched, [same(alternate)]);
    expect(find.text('720p · MF'), findsOneWidget);
    expect(controller.reads, 2);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a successful empty source lookup is not shown as a failure', (
    tester,
  ) async {
    final controller = _RouteController();
    await _openPlayerQuality(tester, controller);
    controller.choices.complete([]);
    await tester.pumpAndSettle();
    expect(find.text('لا توجد مصادر أخرى لهذه الحلقة'), findsOneWidget);
    expect(find.text('إعادة المحاولة'), findsNothing);
    expect(controller.reads, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('long quality summaries keep the RTL gear label usable', (
    tester,
  ) async {
    const server = 'خادم البث العربي ذو الاسم الطويل جداً للبث عالي الجودة';
    final controller = _RouteController(
      initial: const StreamResult(
        url: 'https://offline.test/long',
        source: '$server (عربي مترجم)',
        quality: '1080p',
      ),
    );
    await _openPlayerQuality(tester, controller, openChoices: false);
    final summary = find.text('1080p · $server');
    final label = find.text('الجودة');
    expect(summary, findsOneWidget);
    final text = tester.renderObject<RenderParagraph>(summary);
    expect(text.didExceedMaxLines, isTrue);
    expect(tester.getRect(summary).right, lessThan(tester.getRect(label).left));
    expect(tester.takeException(), isNull);
    await tester.tap(label);
    await tester.pump();
    expect(controller.reads, 1);
    controller.choices.complete([]);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Arabic production player gear delegates the original source', (
    tester,
  ) async {
    final controller = _RouteController();
    await _openPlayerQuality(tester, controller);
    expect(controller.reads, 1);
    expect(find.byType(SourcePickerSkeletonGroup), findsNWidgets(2));
    final alternate = _CountedChoiceSource(
      url: 'https://offline.test/mf',
      rawSource: 'MF (عربي مترجم)',
      quality: '720p',
    );
    controller.choices.complete([
      alternate,
      const StreamResult(
        url: 'https://offline.test/pd',
        source: 'PD (عربي مترجم)',
        quality: '1080p',
      ),
      const StreamResult(
        url: 'https://offline.test/dub',
        source: 'ST (عربي مدبلج)',
        quality: '480p',
      ),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('PD'), findsOneWidget);
    expect(find.text('MF'), findsOneWidget);
    expect(find.text('ST'), findsNothing);
    final sourceReads = alternate.reads;
    debugPrint('PLAYBACK0906_SOURCE_LABEL_READS $sourceReads');
    expect(
      tester.getTopLeft(find.text('PD')).dy,
      lessThan(tester.getTopLeft(find.text('MF')).dy),
    );
    await tester.tap(find.text('MF'));
    await tester.pumpAndSettle();
    expect(controller.switched, [same(alternate)]);
    expect(controller.reads, 1);
    expect(find.text('720p · MF'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    // Matching reuses the parsed label rather than reading the raw
    // provider name again for every candidate.
    expect(sourceReads, 1);
  });

  testWidgets('885 late quality responses cannot populate a new episode', (
    tester,
  ) async {
    final controller = _RouteController();
    await _openPlayerQuality(tester, controller);
    const previous = StreamResult(
      url: 'https://offline.test/old',
      source: 'OLD (عربي مترجم)',
      quality: '720p',
    );
    final pending = controller.choices;
    controller.choices = Completer<List<StreamResult>>()..complete([]);
    controller.reportEpisode('new episode');
    await tester.pump();
    pending.complete([previous]);
    await tester.pumpAndSettle();
    expect(find.text('OLD'), findsNothing);
    expect(find.text('1080p · PD'), findsOneWidget);
    expect(controller.reads, 1);
    await tester.tap(find.text('1080p · PD'));
    await tester.pumpAndSettle();
    expect(find.text('لا توجد مصادر أخرى لهذه الحلقة'), findsOneWidget);
    expect(controller.reads, 2);
    expect(controller.switched, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('886 resolved quality buttons cannot select a prior episode', (
    tester,
  ) async {
    final controller = _RouteController();
    await _openPlayerQuality(tester, controller);
    const previous = StreamResult(
      url: 'https://offline.test/old',
      source: 'OLD (عربي مترجم)',
      quality: '720p',
    );
    controller.choices.complete([previous]);
    await tester.pumpAndSettle();
    expect(find.text('OLD'), findsOneWidget);
    controller.reportEpisode('another episode');
    await tester.pumpAndSettle();
    expect(find.text('OLD'), findsNothing);
    expect(find.text('1080p · PD'), findsOneWidget);
    expect(controller.reads, 1);
    expect(controller.switched, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('887 quality switch updates selection without refetching', (
    tester,
  ) async {
    final controller = _RouteController();
    await _openPlayerQuality(tester, controller);
    const alternate = StreamResult(
      url: 'https://offline.test/alternate',
      source: 'MF (عربي مدبلج)',
      quality: '720p',
    );
    controller.choices.complete([_RouteController.active, alternate]);
    await tester.pumpAndSettle();
    final dubbed = find.byKey(const ValueKey('player-source-mode-dubbed'));
    await tester.tap(dubbed);
    await tester.pumpAndSettle();
    await tester.tap(find.text('MF'));
    await tester.pumpAndSettle();
    controller.choices = Completer<List<StreamResult>>()
      ..complete([_RouteController.active, alternate]);
    await tester.tap(find.text('720p · MF'));
    await tester.pumpAndSettle();
    expect(controller.reads, 1);
    expect(tester.widget<ChoiceChip>(dubbed).selected, isTrue);
    final nodes = tester.widgetList<Semantics>(
      find.ancestor(of: find.text('MF'), matching: find.byType(Semantics)),
    );
    expect(nodes.any((node) => node.properties.selected == true), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('888 gear remains owned when keyboard activity restarts idle', (
    tester,
  ) async {
    final controller = _RouteController();
    await _openPlayerQuality(tester, controller, openChoices: false);
    final controls = find.byType(AnimeWitcherPlayerControls);
    tester.state<AnimeWitcherPlayerControlsState>(controls).onUserInteraction();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('playerSettingsButton')).hitTestable(),
      findsOneWidget,
    );
    expect(find.byType(PlayerSettingsPanel), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('889 outside tap resumes normal chrome inactivity timeout', (
    tester,
  ) async {
    final controller = _RouteController();
    await _openPlayerQuality(tester, controller, openChoices: false);
    await tester.tapAt(const Offset(250, 350));
    await tester.pumpAndSettle();
    expect(find.byType(PlayerSettingsPanel), findsNothing);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('playerSettingsButton')).hitTestable(),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('890 gear location clears the landscape notch', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.viewPadding = const FakeViewPadding(right: 68, top: 14);
    addTearDown(tester.view.resetViewPadding);
    final controller = _RouteController();
    await _openPlayerQuality(tester, controller, openChoices: false);
    final gear = tester.getRect(find.byType(PlayerSettingsPanel));
    expect(gear.right, lessThanOrEqualTo(1280 - 68));
    expect(gear.top, greaterThanOrEqualTo(14));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('891 gear quality rows are full-height touch actions', (
    tester,
  ) async {
    final controller = _RouteController();
    await _openPlayerQuality(tester, controller);
    controller.choices.complete([_RouteController.active]);
    await tester.pumpAndSettle();
    final row = find.ancestor(
      of: find.text('PD'),
      matching: find.byType(InkWell),
    );
    expect(tester.getSize(row).height, greaterThanOrEqualTo(48));
    await tester.tapAt(tester.getCenter(row) + const Offset(0, 20));
    await tester.pumpAndSettle();
    expect(controller.switched, [_RouteController.active]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('892 gear current-quality row has a 48-point touch target', (
    tester,
  ) async {
    final controller = _RouteController();
    await _openPlayerQuality(tester, controller, openChoices: false);
    final row = find.ancestor(
      of: find.text('1080p · PD'),
      matching: find.byType(InkWell),
    );
    expect(tester.getSize(row).height, greaterThanOrEqualTo(48));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('926 pending quality load has a spoken state', (tester) async {
    final controller = _RouteController();
    await _openPlayerQuality(tester, controller);
    expect(find.bySemanticsLabel('جارٍ تحميل مصادر الحلقة'), findsOneWidget);
    expect(find.byType(SourcePickerSkeletonGroup), findsNWidgets(2));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(controller.switched, isEmpty);
    controller.choices.complete([]);
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('جارٍ تحميل مصادر الحلقة'), findsNothing);
    expect(find.byType(SourcePickerSkeletonGroup), findsNothing);
    expect(find.text('لا توجد مصادر أخرى لهذه الحلقة'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    '927 filtering quality starts new source group at its first row',
    (tester) async {
      final controller = _RouteController();
      await _openPlayerQuality(tester, controller);
      controller.choices.complete([
        for (final pair in [('Sub', 'مترجم'), ('Dub', 'مدبلج')])
          for (var index = 0; index < 20; index++)
            StreamResult(
              url: 'https://offline.test/${pair.$1}-$index',
              source: '${pair.$1}-$index (عربي ${pair.$2})',
              quality: '1080p',
            ),
      ]);
      await tester.pumpAndSettle();
      final list = find.descendant(
        of: find.byType(PlayerSettingsPanel),
        matching: find.byType(Scrollable),
      );
      await tester.drag(list, const Offset(0, -320));
      await tester.pumpAndSettle();
      expect(
        tester.state<ScrollableState>(list).position.pixels,
        greaterThan(0),
      );
      await tester.tap(find.byKey(const ValueKey('player-source-mode-dubbed')));
      await tester.pumpAndSettle();
      expect(tester.state<ScrollableState>(list).position.pixels, 0);
      expect(find.text('Dub-0').hitTestable(), findsOneWidget);
      expect(controller.reads, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('928 selected source has a visual marker beyond color', (
    tester,
  ) async {
    final controller = _RouteController();
    await _openPlayerQuality(tester, controller);
    controller.choices.complete([_RouteController.active]);
    await tester.pumpAndSettle();
    final row = find.ancestor(
      of: find.text('PD'),
      matching: find.byType(InkWell),
    );
    final marker = find.descendant(
      of: row,
      matching: find.byIcon(Icons.radio_button_checked_rounded),
    );
    expect(marker, findsOneWidget);
    expect(controller.switched, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('open gear reuses a steady source label during chrome updates', (
    tester,
  ) async {
    final active = _CountedChoiceSource(
      url: 'https://offline.test/active',
      rawSource: 'PD (عربي مترجم)',
      quality: '1080p',
    );
    final controller = _RouteController(initial: active);
    await _openPlayerQuality(tester, controller, openChoices: false);
    expect(find.text('1080p · PD'), findsOneWidget);
    active
      ..reads = 0
      ..qualityReads = 0;
    for (var i = 0; i < 20; i++) {
      controller.reportTitle('Player chrome title $i');
      await tester.pump();
    }
    final reads = (active.reads, active.qualityReads);
    debugPrint('PLAYBACK0917_VISIBLE_QUALITY_READS ${reads.$1}/${reads.$2}');
    expect(find.text('Player chrome title 19'), findsOneWidget);
    expect(find.text('1080p · PD'), findsOneWidget);
    expect(controller.reads, 0);
    // A replacement may display new metadata even if the stream URL is equal.
    final changed = _CountedChoiceSource(
      url: active.url,
      rawSource: 'MF (عربي مترجم)',
      quality: '720p',
    );
    controller.reportSource(changed);
    await tester.pump();
    expect(find.text('720p · MF'), findsOneWidget);
    expect(find.text('1080p · PD'), findsNothing);
    final gear = find.byKey(const ValueKey('playerSettingsButton'));
    await tester.tap(gear);
    await tester.pumpAndSettle();
    expect(find.byType(PlayerSettingsPanel), findsNothing);
    changed.reads = 0;
    await tester.tap(gear);
    await tester.pumpAndSettle();
    expect(find.text('720p · MF'), findsOneWidget);
    expect(changed.reads, greaterThan(0));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(reads, (0, 0));
  });

  testWidgets('quality rows share the active source match inputs', (
    tester,
  ) async {
    final active = _CountedChoiceSource(
      url: 'https://offline.test/active',
      rawSource: 'PD (عربي مدبلج)',
      quality: '1080p',
    );
    final controller = _RouteController(initial: active);
    await _openPlayerQuality(tester, controller);
    const target = StreamResult(
      url: 'https://offline.test/1080',
      source: ' PD (عربي مدبلج) ',
      quality: ' 1080 P ',
    );
    active
      ..reads = 0
      ..qualityReads = 0;
    controller.choices.complete([
      target,
      for (final quality in [1440, 960, 900, 840, 720, 660, 600, 540, 480])
        StreamResult(
          url: 'https://offline.test/$quality',
          source: 'PD (عربي مدبلج)',
          quality: '${quality}p',
        ),
      const StreamResult(
        url: 'https://offline.test/sub',
        source: 'SF (عربي مترجم)',
        quality: '2160p',
      ),
    ]);
    await tester.pumpAndSettle();
    final count = (active.reads, active.qualityReads);
    debugPrint('PLAYBACK0911_ACTIVE_CHOICE_READS ${count.$1}/${count.$2}');
    // Without a matching 1080p entry the default would be the subtitle tab,
    // which is ordered first. The exact whitespace/digit match must prevail.
    expect(find.text('SF'), findsNothing);
    expect(find.text('PD'), findsWidgets);
    expect(find.text('1080p'), findsOneWidget);
    final targetButton = find.text('PD').at(1); // 1440p then 1080p.
    await tester.tap(targetButton);
    await tester.pumpAndSettle();
    expect(controller.switched, [same(target)]);
    expect(controller.reads, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
    // The menu already derived its active key when showing the gear.
    // Completing a new inventory must not re-read even one active label.
    expect(count, (0, 0));
  });
}

// The gear and prefetch cache are real. Only episode/session binding and the
// HTTP transport are fixtures; no catalogue, source URL or video is fetched.
class _TestSettings extends Fake implements SettingsRepository {
  @override
  Map<String, dynamic> getAnimeWitcherSearchSettings() => {};
}

class _NativeRouteController extends _RouteController {
  _NativeRouteController(this.native);
  final AnimeWitcherNativeProvider native;
  @override
  Future<List<StreamResult>> episodeSources() =>
      ref.read(streamSourcePrefetchProvider).sources(native, 'series|ep1');
}

class _ServersTransport implements HttpClientAdapter {
  _ServersTransport(this.first, {this.summary = false});
  final String first;
  final bool summary;
  int constants = 0, summaries = 0, queries = 0;
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? body,
    Future<void>? cancelFuture,
  ) async {
    ResponseBody json(Object data, [int status = 200]) =>
        ResponseBody.fromString(
          jsonEncode(data),
          status,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
    final path = options.uri.path;
    if (path.endsWith('/Settings/constants')) {
      constants++;
      return json({
        'fields': {
          'load_servers_type': {'stringValue': summary ? 'summary' : 'query'},
        },
      });
    }
    if (path.endsWith('/servers2/all_servers')) {
      summaries++;
      return json({}, 404);
    }
    if (options.method == 'POST' &&
        path.endsWith('/anime_list/series/episodes/ep1:runQuery')) {
      queries++;
      if (queries == 1) {
        if (first == '503') return json({}, 503);
        if (first == 'timeout') {
          throw DioException(
            requestOptions: options,
            type: DioExceptionType.connectionTimeout,
          );
        }
        if (first == 'error row') {
          return json([
            {
              'error': {'message': 'catalogue temporarily unavailable'},
            },
          ]);
        }
        if (first == 'empty') {
          return json([
            {'readTime': '2026-01-01T00:00:00Z'},
          ]);
        }
      }
      return json([
        {
          'document': {
            'fields': {
              'name': {'stringValue': 'MF (عربي مترجم)'},
              'link': {'stringValue': 'https://fixture.invalid/mf.mp4'},
              'quality': {'stringValue': '720'},
              'visible': {'booleanValue': true},
            },
          },
        },
      ]);
    }
    throw StateError('Unexpected fixture request: ${options.method} $path');
  }
}

void _addNativeQualityTests() {
  _NativeRouteController controller(_ServersTransport transport) {
    final dio = Dio()..httpClientAdapter = transport;
    addTearDown(() => dio.close(force: true));
    return _NativeRouteController(
      AnimeWitcherNativeProvider(dio, _TestSettings()),
    );
  }

  for (final failure in ['503', 'timeout', 'error row']) {
    testWidgets('native quality lookup $failure can recover through Retry', (
      tester,
    ) async {
      final transport = _ServersTransport(failure);
      final route = controller(transport);
      await _openPlayerQuality(tester, route);
      await tester.pumpAndSettle();
      expect(transport.queries, 1);
      expect(find.text('لا توجد مصادر أخرى لهذه الحلقة'), findsNothing);
      final retry = find.text('إعادة المحاولة');
      expect(retry, findsOneWidget);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(transport.queries, 2);
      expect(transport.constants, 1);
      expect(find.text('720p'), findsOneWidget);
      await tester.tap(find.text('MF'));
      await tester.pumpAndSettle();
      expect(route.switched.single.quality, '720');
      expect(transport.queries, 2);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  testWidgets('native successful empty is kept in the source cache', (
    tester,
  ) async {
    final transport = _ServersTransport('empty');
    final route = controller(transport);
    await _openPlayerQuality(tester, route);
    await tester.pumpAndSettle();
    expect(find.text('لا توجد مصادر أخرى لهذه الحلقة'), findsOneWidget);
    expect(find.text('إعادة المحاولة'), findsNothing);
    expect(await route.episodeSources(), isEmpty);
    expect(transport.queries, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'missing native summary still uses the successful collection fallback',
    (tester) async {
      final transport = _ServersTransport('rows', summary: true);
      final route = controller(transport);
      await _openPlayerQuality(tester, route);
      await tester.pumpAndSettle();
      expect(find.text('MF'), findsOneWidget);
      expect((transport.summaries, transport.queries), (1, 1));
      expect((await route.episodeSources()).single.quality, '720');
      expect((transport.summaries, transport.queries), (1, 1));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
