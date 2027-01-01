import 'dart:io';
import 'dart:ui' as ui show ImageByteFormat;

import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/widgets/subtitle_appearance_dialog.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
// Use the same Flutter Material widgets as the app.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/rendering.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _previewImage = 'assets/images/subtitles_preview_background.jpg';

class _SubtitlePreviewBundle extends CachingAssetBundle {
  _SubtitlePreviewBundle(this.previewBytes);

  final ByteData previewBytes;

  @override
  Future<ByteData> load(String key) {
    if (key == _previewImage) return Future<ByteData>.value(previewBytes);
    return rootBundle.load(key);
  }
}

class _Player extends PlayerController {
  @override
  PlayerState build() => const PlayerState();
}

class _Settings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();
}

class _DragRecord {
  PlayerSettings persisted = const PlayerSettings(
    subEdgeSize: 2,
    subBackgroundColor: 0xff202020,
  );
  final saved = <PlayerSettings>[];
  int applies = 0;
}

class _DragSettings extends _Settings {
  _DragSettings(this.record);
  final _DragRecord record;

  @override
  Future<PlayerSettings> build() async => record.persisted;

  @override
  Future<void> setSubtitleAppearanceSettings(PlayerSettings settings) async {
    record.persisted = settings;
    record.saved.add(settings);
    state = AsyncData(settings);
  }
}

class _DragPlayer extends _Player {
  _DragPlayer(this.record);
  final _DragRecord record;

  @override
  Future<void> applySubtitleSettings() async {
    record.applies++;
  }
}

void main() {
  testWidgets('subtitle preview decodes for the viewport and reuses buckets', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.physicalSize = const Size(860, 1600);
    tester.view.devicePixelRatio = 2;

    // Use the app's Arabic font rather than the much wider test font when
    // laying out the real subtitle settings at a phone width.
    const fontFamily = 'Readex Pro';
    await tester.runAsync(
      () =>
          (FontLoader(fontFamily)..addFont(
                rootBundle.load(
                  'assets/fonts/readex_pro/ReadexPro-Regular.ttf',
                ),
              ))
              .load(),
    );
    // This unwired dialog is exercised directly by tests. Keep the original
    // JPEG out of the app bundle while exercising the real image decoder.
    final manifest = await tester.runAsync(
      () => AssetManifest.loadFromAssetBundle(rootBundle),
    );
    expect(manifest!.listAssets(), isNot(contains(_previewImage)));
    final previewBundle = _SubtitlePreviewBundle(
      ByteData.sublistView(File(_previewImage).readAsBytesSync()),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          playerControllerProvider.overrideWith(_Player.new),
          playerSettingsProvider.overrideWith(_Settings.new),
        ],
        child: MaterialApp(
          theme: ThemeData(fontFamily: fontFamily),
          home: DefaultAssetBundle(
            bundle: previewBundle,
            child: const SubtitleAppearanceDialog(wasPlaying: false),
          ),
        ),
      ),
    );

    final preview = find.descendant(
      of: find.byType(SubtitleAppearanceDialog),
      matching: find.byType(Image),
    );
    final rawImage = find.descendant(
      of: preview,
      matching: find.byType(RawImage),
    );
    Future<(int?, int?)> decodedSize() async {
      final provider = tester.widget<Image>(preview).image;
      await tester.runAsync(
        () => precacheImage(
          provider,
          tester.element(preview),
        ).timeout(const Duration(seconds: 10)),
      );
      await tester.pump();
      final image = tester.widget<RawImage>(rawImage);
      expect(image.fit, BoxFit.cover);
      return (image.image?.width, image.image?.height);
    }

    expect(await decodedSize(), (1024, 682));
    final firstProvider = tester.widget<Image>(preview).image;
    tester.view.physicalSize = const Size(900, 1600);
    await tester.pump();
    expect(tester.widget<Image>(preview).image, firstProvider);

    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = const Size(1290, 2400);
    await tester.pump();
    expect(await decodedSize(), (1536, 1023));

    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(3840, 2160);
    await tester.pump();
    expect(tester.widget<Image>(preview).image, isA<AssetImage>());
    expect(await decodedSize(), (2560, 1706));
    expect(tester.takeException(), isNull);
  });
  testWidgets('subtitle slider samples preserve the stationary form', (tester) async {
    const stock = bool.fromEnvironment('CYCLE30_SUBTITLE_FORM_BASELINE');
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    const fontFamily = 'Readex Pro';
    await tester.runAsync(() => (FontLoader(fontFamily)..addFont(
      rootBundle.load('assets/fonts/readex_pro/ReadexPro-Regular.ttf'),
    )).load());
    final previewBundle = _SubtitlePreviewBundle(
      ByteData.sublistView(File(_previewImage).readAsBytesSync()),
    );
    final capture = GlobalKey();
    final record = _DragRecord();
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(ProviderScope(
        overrides: [
          playerControllerProvider.overrideWith(() => _DragPlayer(record)),
          playerSettingsProvider.overrideWith(() => _DragSettings(record)),
        ],
        child: MaterialApp(
          locale: const Locale('ar'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: ThemeData(fontFamily: fontFamily),
          home: Scaffold(body: Builder(builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => DefaultAssetBundle(bundle: previewBundle,
                child: RepaintBoundary(key: capture,
                  child: const SubtitleAppearanceDialog(wasPlaying: false),
                ),
              ),
            )),
            child: const Text('Open subtitles'),
          ))),
        ),
      ));
      final opener = find.text('Open subtitles');
      final container = ProviderScope.containerOf(tester.element(opener), listen: false);
      await container.read(playerSettingsProvider.future);
      await tester.pump();
      final dialog = find.byType(SubtitleAppearanceDialog);
      Future<void> open() async {
        await tester.tap(opener);
        await tester.pumpAndSettle();
        expect(dialog, findsOneWidget);
      }
      await open();
      Finder dpad(double max) => find.byWidgetPredicate(
        (w) => w is DpadSlider && w.max == max,
        skipOffstage: false,
      );
      Finder slider(double max) => find.descendant(
        of: dpad(max), matching: find.byType(Slider, skipOffstage: false),
        skipOffstage: false,
      );
      double value(double max) => tester.widget<DpadSlider>(dpad(max)).value;
      final caption = find.text('سطر ترجمة تجريبي');
      final previewShift = find.ancestor(of: caption.first, matching: find.byWidgetPredicate(
        (w) => w is Transform && w.child is FittedBox,
      ));
      double shift() => tester.widget<Transform>(previewShift).transform.storage[13];
      final preview = find.descendant(of: dialog, matching: find.byType(Image));
      final rawImage = find.descendant(of: preview, matching: find.byType(RawImage));
      await tester.runAsync(() => precacheImage(tester.widget<Image>(preview).image,
        tester.element(preview)).timeout(const Duration(seconds: 10)));
      await tester.pumpAndSettle();
      expect(tester.widget<RawImage>(rawImage).image, isNotNull);
      expect(value(400), 20);
      expect(value(1), .5);
      expect(value(60), 2);
      expect(shift(), -4);
      final elevation = slider(400);
      await tester.ensureVisible(elevation);
      await tester.pumpAndSettle();
      expect(elevation.hitTestable(), findsOneWidget);
      expect(Directionality.of(tester.element(elevation)), TextDirection.ltr);
      final track = tester.getRect(elevation);
      final pastLeft = Offset(track.left - 20, track.center.dy);
      final pastRight = Offset(track.right + 20, track.center.dy);
      final gesture = await tester.startGesture(track.center);
      await tester.pump();
      await gesture.moveTo(pastRight);
      await tester.pump(const Duration(milliseconds: 16));
      expect(value(400), 400);
      await gesture.moveTo(pastLeft);
      await tester.pump(const Duration(milliseconds: 16));
      expect(value(400), 0);
      final header = find.byType(AppBar);
      final staticCard = find.ancestor(
        of: find.text('حجم الخط', skipOffstage: false),
        matching: find.byType(DpadSettingCard, skipOffstage: false),
      );
      expect(staticCard, findsOneWidget);
      final headerRect = tester.getRect(header);
      var lastHeader = tester.widget<AppBar>(header);
      var lastCard = tester.widget<DpadSettingCard>(staticCard);
      var lastSlider = tester.widget<DpadSlider>(dpad(400));
      var headers = 0, cards = 0, sliders = 0;
      for (var i = 0; i < 12; i++) {
        final high = i.isEven;
        await gesture.moveTo(high ? pastRight : pastLeft);
        await tester.pump(const Duration(milliseconds: 16));
        expect(value(400), high ? 400 : 0);
        expect(tester.widget<DpadSlider>(dpad(400)).labelText, high ? '400dp' : '0dp');
        expect(shift(), high ? -80 : 0);
        final nextHeader = tester.widget<AppBar>(header);
        final nextCard = tester.widget<DpadSettingCard>(staticCard);
        final nextSlider = tester.widget<DpadSlider>(dpad(400));
        if (!identical(nextHeader, lastHeader)) headers++;
        if (!identical(nextCard, lastCard)) cards++;
        if (!identical(nextSlider, lastSlider)) sliders++;
        lastHeader = nextHeader;
        lastCard = nextCard;
        lastSlider = nextSlider;
        expect(tester.getRect(header), headerRect);
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect((headers, cards, sliders), stock ? (12, 12, 12) : (0, 0, 12));
      // Exercise the actual D-pad Focus owner, not a directly called callback.
      final sliderTheme = find.descendant(of: dpad(400), matching: find.byType(SliderTheme)).first;
      final node = Focus.of(tester.element(sliderTheme), createDependency: false);
      node.requestFocus();
      await tester.pumpAndSettle();
      expect(node.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(node.hasPrimaryFocus, isTrue);
      expect(value(400), 10);
      expect(shift(), -2);
      expect(find.text('10dp'), findsOneWidget);
      Future<String?> pixels() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(capture));
        return tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          try {
            final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
            return sha256.convert(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes)).toString();
          } finally { image.dispose(); }
        });
      }
      final frame = await pixels();
      expect(frame, isNotNull);
      debugPrint('CYCLE30_SUBTITLE_FORM header_configs=$headers card_configs=$cards slider_configs=$sliders settled_sha256=$frame');

      Future<void> moveToLimit(double max, {required bool high}) async {
        final control = slider(max);
        await tester.ensureVisible(control);
        await tester.pumpAndSettle();
        expect(control.hitTestable(), findsOneWidget);
        final bounds = tester.getRect(control);
        final drag = await tester.startGesture(bounds.center);
        await tester.pump();
        await drag.moveTo(Offset(high ? bounds.right + 20 : bounds.left - 20, bounds.center.dy));
        await tester.pump(const Duration(milliseconds: 16));
        await drag.up();
        await tester.pumpAndSettle();
        expect(value(max), high ? max : tester.widget<DpadSlider>(dpad(max)).min);
      }
      await moveToLimit(1, high: true);
      expect(tester.widget<DpadSlider>(dpad(1)).labelText, '100%');
      expect(find.ancestor(of: caption.first, matching: find.byWidgetPredicate((w) =>
        w is Container && w.decoration is BoxDecoration &&
        (w.decoration! as BoxDecoration).color == const Color(0xff202020),
      )), findsOneWidget);
      await moveToLimit(60, high: true);
      expect(tester.widget<DpadSlider>(dpad(60)).labelText, '60px');
      expect(tester.widgetList<Text>(caption).singleWhere((w) => w.style?.foreground != null).style!.foreground!.strokeWidth, 60);
      // Another ordinary form action and resize must retain all latest sliders.
      final edgeCard = find.ancestor(of: find.text('سُمك حواف النص', skipOffstage: false),
        matching: find.byType(DpadSettingCard, skipOffstage: false));
      final edgeSwitch = find.descendant(of: edgeCard, matching: find.byType(Switch, skipOffstage: false), skipOffstage: false);
      await tester.ensureVisible(edgeSwitch);
      await tester.pumpAndSettle();
      await tester.tap(edgeSwitch);
      await tester.pumpAndSettle();
      expect(dpad(60), findsNothing);
      expect(value(1), 1);
      expect(value(400), 10);
      await tester.tap(edgeSwitch);
      await tester.pumpAndSettle();
      expect(value(60), 2);
      tester.view.physicalSize = const Size(1160, 880);
      await tester.pumpAndSettle();
      expect(value(1), 1);
      expect(value(400), 10);
      expect(value(60), 2);
      expect(shift(), -2);
      Future<void> tapButton(String label) async {
        final control = find.byWidgetPredicate((w) => w is DpadButton && w.label == label, skipOffstage: false);
        await tester.ensureVisible(control);
        await tester.pumpAndSettle();
        await tester.tap(control);
        await tester.pumpAndSettle();
      }
      await tapButton('تطبيق الإعدادات');
      expect(dialog, findsNothing);
      expect(record.applies, 1);
      expect(record.saved, hasLength(1));
      expect(record.saved.single.subElevation, 10);
      expect(record.saved.single.subBackgroundOpacity, 1);
      expect(record.saved.single.subEdgeSize, 2);
      await open();
      expect(value(400), 10);
      await moveToLimit(400, high: true);
      await tapButton('إلغاء');
      expect(dialog, findsNothing);
      expect(record.saved, hasLength(1));
      expect(record.applies, 1);
      await open();
      expect(value(400), 10);
      await tapButton('إعادة الضبط');
      expect(value(400), 20);
      expect(value(1), .5);
      expect(dpad(60), findsNothing);
      expect(shift(), -4);
      await tapButton('تطبيق الإعدادات');
      expect(dialog, findsNothing);
      expect(record.saved, hasLength(2));
      expect(record.saved.last.subElevation, 20);
      expect(record.saved.last.subBackgroundOpacity, .5);
      expect(record.saved.last.subEdgeSize, isNull);
      expect(record.applies, 2);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });
}
