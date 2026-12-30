import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/account_image_crop_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import '../../../support/arabic_surface_capture.dart';

const _shotBoundary = ValueKey('crop-surface');
final _slider = find.byType(Slider);
final _apply = find.widgetWithText(FilledButton, 'استخدام الصورة');
final _reset = find.widgetWithText(OutlinedButton, 'إعادة الضبط');
final _canvas = find.byWidgetPredicate(
  (widget) => widget is GestureDetector && widget.onScaleUpdate != null,
);

/// Synthetic source, no access to the gallery or to a real account.
final _cover = () {
  final image = img.Image(width: 336, height: 224);
  for (final pixel in image) {
    final x = pixel.x;
    final y = pixel.y;
    final rise = (x - 110).abs() * 0.6 + 91;
    final hill = (x - 255).abs() * 0.3 + 124;
    if (y > hill) {
      pixel.setRgb(12, 31, 51);
    } else if (y > rise) {
      pixel.setRgb(44, 64, 86);
    } else if ((x - 210) * (x - 210) + (y - 100) * (y - 100) < 1225) {
      pixel.setRgb(255, 242, 197);
    } else {
      pixel.setRgb(45 + y, 65 + y * 0.5, 147 - y * .2);
    }
  }
  return img.encodePng(image);
}();

Future<void> _open(
  WidgetTester t, {
  Size size = const Size(390, 844),
  double scale = 1,
  bool badImage = false,
  AnimeWitcherProfileImageKind kind = AnimeWitcherProfileImageKind.avatar,
  void Function(Uint8List?)? onComplete,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: AppTheme.createLightTheme(null)
          .copyWith(platform: TargetPlatform.iOS),
      builder: (context, child) => RepaintBoundary(
        key: _shotBoundary,
        child: MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final result = await showAnimeWitcherAccountImageCropper(
                context,
                bytes: badImage ? Uint8List(20) : _cover,
                kind: kind,
              );
              onComplete?.call(result);
            },
            child: const Text('فتح'),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('فتح'));
  await t.pump();
  final target = badImage ? find.text('إعادة المحاولة') : _slider;
  for (var i = 0; i < 250 && target.evaluate().isEmpty; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
    await t.pump(const Duration(milliseconds: 16));
  }
  expect(target, findsOneWidget);
  await t.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadArabicSurfaceFonts);

  testWidgets(
    'L061 landscape cover leaves a usable view alongside the actions',
    (t) async {
      await _open(
        t,
        size: const Size(772, 354),
        kind: AnimeWitcherProfileImageKind.cover,
      );
      await captureArabicSurface(t, _shotBoundary, 'cover-landscape');
      final bounds = t.getRect(_canvas);
      expect(bounds.height, greaterThanOrEqualTo(220));
      expect(bounds.overlaps(t.getRect(_apply)), isFalse);
      expect(_apply.hitTestable(), findsOneWidget);
      expect(_reset.hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'L062 enlarged labels scroll without displacing the crop canvas',
    (t) async {
      await _open(t, size: const Size(320, 480), scale: 2.25);
      final before = t.getRect(_canvas);
      expect(before.height, greaterThanOrEqualTo(160));
      await t.ensureVisible(_apply);
      await t.pumpAndSettle();
      expect(_apply.hitTestable(), findsOneWidget);
      expect(t.getRect(_canvas), before);
      for (final text in ['إعادة الضبط', 'استخدام الصورة']) {
        final paragraph = t.renderObject<RenderParagraph>(find.text(text));
        expect(paragraph.didExceedMaxLines, isFalse);
        expect(paragraph.size.width, greaterThan(100));
      }
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('L063 a failed decode has a reachable retry in short landscape', (
    t,
  ) async {
    await _open(t, size: const Size(620, 250), scale: 2, badImage: true);
    final retry = find.text('إعادة المحاولة');
    await t.ensureVisible(retry);
    await t.pumpAndSettle();
    expect(retry.hitTestable(), findsOneWidget);
    await t.tap(retry);
    await t.pump();
    for (var i = 0; i < 250 && retry.evaluate().isEmpty; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 8)),
      );
      await t.pump(const Duration(milliseconds: 16));
    }
    await t.pumpAndSettle();
    expect(retry, findsOneWidget);
    await t.tap(find.byIcon(Icons.close_rounded));
    await t.pumpAndSettle();
    expect(find.text('فتح'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('L064 a tap can fine-tune the frame and stop at its limit', (
    t,
  ) async {
    await _open(t);
    await captureArabicSurface(t, _shotBoundary, 'avatar-portrait');
    final larger = find.byIcon(Icons.add_rounded);
    final smaller = find.byIcon(Icons.remove_rounded);
    await t.tap(larger);
    await t.pumpAndSettle();
    expect(t.widget<Slider>(_slider).value, closeTo(.93, 1e-6));
    for (var i = 0; i < 2; i++) {
      await t.tap(larger);
      await t.pumpAndSettle();
    }
    expect(t.widget<Slider>(_slider).value, 1);
    expect(
      t
          .widget<IconButton>(
            find.widgetWithIcon(IconButton, Icons.add_rounded),
          )
          .onPressed,
      isNull,
    );
    await t.tap(smaller);
    await t.pumpAndSettle();
    expect(t.widget<Slider>(_slider).value, closeTo(.95, 1e-6));
    await t.tap(_reset);
    await t.pumpAndSettle();
    expect(t.widget<Slider>(_slider).value, closeTo(.88, 1e-6));
  });

  testWidgets(
    'L065 accessible percentage is the actual frame ratio, not the track position',
    (t) async {
      await _open(t);
      t.widget<Slider>(_slider).onChanged!(.2);
      await t.pumpAndSettle();
      String spokenRatio() {
        final values = <String>[];
        void collect(SemanticsNode n) {
          final data = n.getSemanticsData();
          if (data.hasAction(ui.SemanticsAction.increase)) {
            values.add(data.value);
          }
          n.visitChildren((child) {
            collect(child);
            return true;
          });
        }

        collect(t.getSemantics(_slider));
        return values.single;
      }

      expect(spokenRatio(), '20%');
      t.widget<Slider>(_slider).onChanged!(.6);
      await t.pumpAndSettle();
      expect(spokenRatio(), '60%');
    },
  );

  testWidgets(
    'L066 the middle of a small avatar moves instead of grabbing a resize handle',
    (t) async {
      await _open(t, size: const Size(320, 680));
      t.widget<Slider>(_slider).onChanged!(.2);
      await t.pumpAndSettle();
      final rect = t.getRect(_canvas);
      final overlay = find
          .descendant(of: _canvas, matching: find.byType(CustomPaint))
          .last;
      final original = t.widget<CustomPaint>(overlay).painter!;
      final start = rect.center + const Offset(2, 0);
      final gesture = t.widget<GestureDetector>(_canvas);
      gesture.onScaleStart!(
        ScaleStartDetails(
          focalPoint: start,
          localFocalPoint: start - rect.topLeft,
        ),
      );
      gesture.onScaleUpdate!(
        ScaleUpdateDetails(
          focalPoint: start + const Offset(36, 0),
          localFocalPoint: start - rect.topLeft + const Offset(36, 0),
        ),
      );
      await t.pump();
      expect(t.widget<Slider>(_slider).value, closeTo(.2, 1e-6));
      expect(
        t.widget<CustomPaint>(overlay).painter!.shouldRepaint(original),
        isTrue,
      );
    },
  );

  for (final kind in AnimeWitcherProfileImageKind.values) {
    testWidgets('moving crop center keeps controls idle (${kind.name})', (t) async {
      Uint8List? output;
      var deliveries = 0;
      await _open(t, kind: kind, onComplete: (bytes) {
        deliveries++;
        output = bytes;
      });
      t.widget<Slider>(_slider).onChanged!(.55);
      await t.pumpAndSettle();
      final overlay = find.descendant(of: _canvas, matching: find.byType(CustomPaint)).last;
      final canvasBounds = t.getRect(_canvas);
      final sliderBounds = t.getRect(_slider);
      final applyBounds = t.getRect(_apply);
      final resetBounds = t.getRect(_reset);
      final screen = t.element(find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_AnimeWitcherAccountImageCropScreen',
      ));
      final slider = t.element(_slider);
      final render = t.renderObject<RenderRepaintBoundary>(find.byKey(_shotBoundary));
      Future<String> digest() async => (await t.runAsync(() async {
        final frame = await render.toImage();
        try {
          final pixels = await frame.toByteData(format: ui.ImageByteFormat.rawRgba);
          return sha256.convert(Uint8List.sublistView(pixels!)).toString();
        } finally {
          frame.dispose();
        }
      }))!;
      final gesture = await t.startGesture(canvasBounds.center);
      // Cross the recognizer's touch slop before counting true pan frames.
      await gesture.moveBy(const Offset(32, 32));
      await t.pump();
      final frames = <String>[await digest()];
      var screenBuilds = 0;
      var sliderBuilds = 0;
      final previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previous?.call(element, builtOnce);
        if (identical(element, screen)) screenBuilds++;
        if (identical(element, slider)) sliderBuilds++;
      };
      const samples = 12;
      const baseline = bool.fromEnvironment('CROP_CENTER_PAN_BASELINE');
      try {
        for (var i = 0; i < samples; i++) {
          final prior = t.widget<CustomPaint>(overlay).painter!;
          await gesture.moveBy(const Offset(3, 1));
          await t.pump(const Duration(milliseconds: 16));
          expect(t.widget<CustomPaint>(overlay).painter!.shouldRepaint(prior), isTrue);
          expect(t.widget<Slider>(_slider).value, .55);
          expect(t.widget<Slider>(_slider).semanticFormatterCallback!(.55), '55%');
          expect(t.element(_slider), same(slider));
          expect(t.getRect(_canvas), canvasBounds);
          expect(t.getRect(_slider), sliderBounds);
          expect(t.getRect(_apply), applyBounds);
          expect(t.getRect(_reset), resetBounds);
          expect(t.widget<FilledButton>(_apply).onPressed, isNotNull);
          expect(t.widget<OutlinedButton>(_reset).onPressed, isNotNull);
          frames.add(await digest());
        }
        expect(frames.toSet(), hasLength(samples + 1));
        debugPrint('CROP_LIVE_PAN ${kind.name} samples=$samples '
            'screen_builds=$screenBuilds slider_builds=$sliderBuilds');
        debugPrint('CROP_LIVE_PAN_PIXELS ${kind.name} ${frames.join(' ')}');
        expect(screenBuilds, baseline ? samples : 0);
        expect(sliderBuilds, baseline ? samples : 0);
      } finally {
        debugOnRebuildDirtyWidget = previous;
        await gesture.up();
      }
      await t.pumpAndSettle();
      expect(await digest(), frames.last);
      await t.tap(_apply);
      await t.pump();
      expect(t.widget<FilledButton>(_apply).onPressed, isNull);
      for (var i = 0; i < 500 && deliveries == 0; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await t.pump(const Duration(milliseconds: 16));
      }
      await t.pumpAndSettle();
      expect(deliveries, 1);
      final bytes = output!;
      final decoded = img.decodeJpg(bytes)!;
      final isAvatar = kind == AnimeWitcherProfileImageKind.avatar;
      expect(decoded.width, isAvatar ? 720 : 1400);
      expect(decoded.height, isAvatar ? 720 : 800);
      debugPrint('CROP_LIVE_PAN_EXPORT ${kind.name} ${sha256.convert(bytes)}');
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
    'L067 Back cannot discard a submitted profile picture mid-export',
    (t) async {
      var deliveries = 0;
      Uint8List? bytes;
      await _open(
        t,
        onComplete: (result) {
          deliveries++;
          bytes = result;
        },
      );
      await t.tap(_apply);
      await t.pump();
      expect(t.widget<FilledButton>(_apply).onPressed, isNull);
      await t.binding.handlePopRoute();
      for (var i = 0; i < 300 && deliveries == 0; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await t.pump(const Duration(milliseconds: 16));
      }
      await t.pumpAndSettle();
      expect(deliveries, 1);
      expect(bytes, isNotNull);
      expect(img.decodeJpg(bytes!)?.width, 720);
      expect(find.text('فتح'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('a small avatar edge still resizes the frame', (t) async {
    await _open(t, size: const Size(320, 680));
    t.widget<Slider>(_slider).onChanged!(.2);
    await t.pumpAndSettle();
    final rect = t.getRect(_canvas);
    final radius = (rect.width - 24) / 1.5 * .1;
    final start = rect.center + Offset(radius, 0);
    final gesture = t.widget<GestureDetector>(_canvas);
    gesture.onScaleStart!(
      ScaleStartDetails(
        focalPoint: start,
        localFocalPoint: start - rect.topLeft,
      ),
    );
    gesture.onScaleUpdate!(
      ScaleUpdateDetails(
        focalPoint: start + Offset(radius, 0),
        localFocalPoint: start - rect.topLeft + Offset(radius, 0),
      ),
    );
    await t.pump();
    expect(t.widget<Slider>(_slider).value, closeTo(.4, 1e-5));
  });

  testWidgets(
    'editor rotation preserves the selected region and reset remains reachable',
    (t) async {
      await _open(t, size: const Size(375, 724));
      t.widget<Slider>(_slider).onChanged!(.57);
      await t.pumpAndSettle();
      t.view.physicalSize = const Size(724, 375);
      await t.pumpAndSettle();
      expect(t.widget<Slider>(_slider).value, closeTo(.57, 1e-6));
      expect(_reset.hitTestable(), findsOneWidget);
      await t.tap(_reset);
      await t.pumpAndSettle();
      expect(t.widget<Slider>(_slider).value, closeTo(.88, 1e-6));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('an export under another page resolves only its own editor', (
    t,
  ) async {
    var delivered = false;
    Uint8List? bytes;
    await _open(
      t,
      onComplete: (result) {
        delivered = true;
        bytes = result;
      },
    );
    final navigator = Navigator.of(t.element(_apply));
    await t.tap(_apply);
    await t.pump();
    unawaited(
      navigator.push(
        MaterialPageRoute<Uint8List>(
          builder: (_) => const Scaffold(body: Text('وجهة جديدة')),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    for (
      var i = 0;
      i < 300 && !delivered && find.text('وجهة جديدة').evaluate().isNotEmpty;
      i++
    ) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await t.pump(const Duration(milliseconds: 16));
    }
    await t.pumpAndSettle();
    expect(find.text('وجهة جديدة'), findsOneWidget);
    expect(bytes, isNotNull);
    expect(img.decodeJpg(bytes!)?.width, 720);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('فتح'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'queued slider and reset cannot move the preview after export starts',
    (t) async {
      var done = false;
      await _open(t, onComplete: (_) => done = true);
      final slide = t.widget<Slider>(_slider).onChanged!;
      slide(.48);
      await t.pumpAndSettle();
      final reset = t.widget<OutlinedButton>(_reset).onPressed!;
      final save = t.widget<FilledButton>(_apply).onPressed!;
      save();
      slide(.67);
      reset();
      await t.pump();
      final preview = t.widget<Slider>(_slider).value;
      for (var i = 0; i < 300 && !done; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await t.pump(const Duration(milliseconds: 16));
      }
      await t.pumpAndSettle();
      expect(done, isTrue);
      expect(preview, closeTo(.48, 1e-6));
    },
  );

  double onBlack(WidgetTester t, Finder text) {
    final color = t.renderObject<RenderParagraph>(text).text.style!.color!;
    return (Color.alphaBlend(color, Colors.black).computeLuminance() + .05) /
        .05;
  }

  testWidgets(
    'the account editor title remains legible over black in light mode',
    (t) async {
      await _open(t);
      expect(
        onBlack(t, find.text('قص صورة الحساب')),
        greaterThanOrEqualTo(4.5),
      );
    },
  );

  testWidgets(
    'the editor close glyph stays distinct from the canvas in light mode',
    (t) async {
      await _open(t, kind: AnimeWitcherProfileImageKind.cover);
      final glyph = find.descendant(
        of: find.byIcon(Icons.close_rounded),
        matching: find.byType(RichText),
      );
      expect(onBlack(t, glyph), greaterThanOrEqualTo(3));
      await t.tap(find.byIcon(Icons.close_rounded));
      await t.pumpAndSettle();
      expect(find.text('فتح'), findsOneWidget);
    },
  );

  testWidgets(
    'the reset command has readable enabled contrast on the black panel',
    (t) async {
      await _open(t);
      expect(onBlack(t, find.text('إعادة الضبط')), greaterThanOrEqualTo(4.5));
    },
  );

  testWidgets('the failed-image retry keeps text contrast in light mode', (
    t,
  ) async {
    await _open(t, badImage: true);
    await captureArabicSurface(t, _shotBoundary, 'cover-error');
    expect(onBlack(t, find.text('إعادة المحاولة')), greaterThanOrEqualTo(4.5));
  });
}
