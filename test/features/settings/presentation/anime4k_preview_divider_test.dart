import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/data/upscaling_preview_renderer.dart';
import 'package:animewitcher/features/player/presentation/widgets/anime4k_sample_preview.dart';
import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import '../../../support/memory_storage_service.dart';
import '../../../support/widget_completion.dart';
import 'settings_navigation.dart';

const _frame = ValueKey<String>('anime4k-comparison-frame');

final class _Storage extends MemoryStorageService {
  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      (settings[key] ?? defaultValue) as T?;

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    settings[key] = value;
  }
}

const _shader = 'Anime4K_Restore_CNN_M.glsl';
const _before = Color.fromARGB(255, 71, 34, 43);
const _after = Color.fromARGB(255, 18, 83, 43);

/// Deliberately different reference and enhanced PNGs. This exercises the
/// actual Settings route, file resolution, decoding and swipe rasterization,
/// without making the Flutter test depend on an installed GPU/mpv renderer.
final class _Renderer implements UpscalingPreviewRenderer {
  final requests = <UpscalingPreviewRequest>[];

  @override
  Future<UpscalingPreviewResult> render(
    UpscalingPreviewRequest request, {
    bool Function()? isCancelled,
  }) async {
    requests.add(request);
    Uint8List png(int r, int g) => img.encodePng(
      img.Image(width: 448, height: 224)..clear(img.ColorRgb8(r, g, 43)),
    );
    return UpscalingPreviewResult.available(
      originalPng: png(71, 34),
      enhancedPng: png(18, 83),
      width: 448,
      height: 224,
    );
  }
}

final _preview = find.byType(Anime4kSamplePreview);
final _tile = find.byKey(const ValueKey('anime4k-settings'));
final _surface = find.byKey(const ValueKey('shader-preview-surface'));
final _adjust = find.byKey(const ValueKey('shader-preview-adjust'));
Finder _status(String state) =>
    find.byKey(ValueKey('shader-preview-state-$state'));
final _clip = find.descendant(
  of: _preview,
  matching: find.byWidgetPredicate(
    (widget) => widget is ClipRect && widget.clipper != null,
  ),
);
final _images = find.descendant(of: _preview, matching: find.byType(Image));
final _painted = find.descendant(of: _preview, matching: find.byType(RawImage));

Future<void> _mountSettings(
  WidgetTester tester,
  Size viewport,
  _Renderer renderer, {
  String shaderDirectory = '',
}) async {
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.binding.setSurfaceSize(viewport);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final storage = _Storage()
    ..settings['player_anime4k_enabled'] = true
    ..settings['player_anime4k_mode'] = 'a'
    ..settings['player_anime4k_quality'] = 'm'
    ..settings['player_anime4k_shader_dir'] = shaderDirectory;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        appVersionProvider.overrideWith((ref) async => 'fixture'),
        deviceProfileProvider.overrideWith(
          (ref) async => const DeviceProfile(),
        ),
        upscalingPreviewRendererProvider.overrideWithValue(renderer),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) =>
            RepaintBoundary(key: _frame, child: child!),
        home: const SettingsScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await openSettingsSection(tester, SettingsSection.player);
  final scroll = find
      .descendant(
        of: find.byType(SettingsScreen),
        matching: find.byType(Scrollable),
      )
      .first;
  await tester.scrollUntilVisible(
    _tile,
    245,
    scrollable: scroll,
    maxScrolls: 45,
  );
}

Future<void> _open(
  WidgetTester tester, {
  required String shaderDirectory,
}) async {
  final title = find.descendant(of: _tile, matching: find.text('Anime4K'));
  await Scrollable.ensureVisible(tester.element(title), alignment: 0.5);
  await tester.pumpAndSettle();
  expect(tester.widget<SettingsTile>(_tile).title, 'Anime4K');
  expect(title.hitTestable(), findsOneWidget);
  await tester.tap(title);
  final state = shaderDirectory.isEmpty ? 'original' : 'enhanced';
  await pumpUntil(
    tester,
    () =>
        _status(state).evaluate().length == 1 &&
        _painted.evaluate().length == 2 &&
        tester.widgetList<RawImage>(_painted).every((w) => w.image != null),
    'decoded layers in the real Anime4K Settings dialog ($state)',
  );
  await Scrollable.ensureVisible(tester.element(_preview), alignment: 0.5);
  await tester.pumpAndSettle();
  expect(_surface.hitTestable(), findsOneWidget);
  final view = tester.widget<Anime4kSamplePreview>(_preview);
  expect(view.mode, Anime4kMode.a);
  expect(view.quality, Anime4kQuality.m);
  expect(view.shaderDirectory, shaderDirectory);
}

double _fraction(WidgetTester tester) {
  final rendered = tester.renderObject<RenderClipRect>(_clip);
  return rendered.clipper!.getClip(rendered.size).right / rendered.size.width;
}

Future<({Digest digest, Color probe})> _samplePaint(
  WidgetTester tester,
  Rect rect,
) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_frame),
  );
  final raster = await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final pixels = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final view = pixels.buffer.asUint8List(
        pixels.offsetInBytes,
        pixels.lengthInBytes,
      );
      final left = (rect.left + 10).ceil();
      final top = rect.center.dy.floor() - 12;
      final rowBytes = ((rect.right - 10).floor() - left) * 4;
      final sample = Uint8List(rowBytes * 24);
      for (var i = 0; i < 24; i++) {
        final row = ((top + i) * image.width + left) * 4;
        sample.setRange(i * rowBytes, (i + 1) * rowBytes, view, row);
      }
      // Fixed probe falls right of the starting divider and left of the
      // divider after the drag, so a moving white line alone cannot pass.
      final probe =
          (rect.center.dy.floor() * image.width +
              (rect.left + rect.width * 0.7).floor()) *
          4;
      return (
        digest: sha256.convert(sample),
        probe: Color.fromARGB(
          view[probe + 3],
          view[probe],
          view[probe + 1],
          view[probe + 2],
        ),
      );
    } finally {
      image.dispose();
    }
  });
  expect(raster, isNotNull);
  return raster!;
}

void main() {
  for (final viewport in [const Size(1100, 950), const Size(430, 910)]) {
    testWidgets('Anime4K comparison drag changes only paint at $viewport', (
      tester,
    ) async {
      final folder = Directory.systemTemp.createTempSync('aw-divider-');
      addTearDown(() => folder.deleteSync(recursive: true));
      File('${folder.path}${Platform.pathSeparator}$_shader')
          .writeAsStringSync('//!DESC Test-only Restore M fixture\n');
      final renderer = _Renderer();
      await _mountSettings(
        tester,
        viewport,
        renderer,
        shaderDirectory: folder.path,
      );
      await _open(tester, shaderDirectory: folder.path);
      expect(renderer.requests, hasLength(1));
      final request = renderer.requests.single;
      expect(request.anime4kShaderDirectory, folder.path);
      expect(request.installedAnime4kPipeline!.files, [_shader]);
      expect(request.anime4kMode, Anime4kMode.a);
      expect(request.anime4kQuality, Anime4kQuality.m);

      final rect = tester.getRect(_surface);
      Offset point(double fraction) =>
          Offset(rect.left + rect.width * fraction, rect.center.dy);
      expect(_fraction(tester), closeTo(0.5, 0.0001));
      final start = await _samplePaint(tester, rect);
      expect(start.probe, _before);
      final imageConfigs = Set<Image>.identity();
      final gestureConfigs = Set<GestureDetector>.identity();
      void observe() {
        imageConfigs.addAll(tester.widgetList<Image>(_images));
        gestureConfigs.add(tester.widget<GestureDetector>(_surface));
      }

      observe();
      await tester.tapAt(point(0.001));
      await tester.pump();
      expect(_fraction(tester), closeTo(0.02, 0.0001));
      observe();
      final drag = await tester.startGesture(point(0.1));
      await drag.moveTo(point(0.24));
      await tester.pump();
      for (var i = 0; i < 24; i++) {
        final fraction = 0.26 + (0.94 - 0.26) * i / 23;
        await drag.moveTo(point(fraction));
        await tester.pump();
        expect(_fraction(tester), closeTo(fraction, 0.001));
        observe();
      }
      await drag.up();
      await tester.pump();
      final right = await _samplePaint(tester, rect);
      expect(right.probe, _after);
      expect(right.digest, isNot(start.digest));

      await tester.tapAt(point(0.5));
      await tester.pump();
      expect(_fraction(tester), closeTo(0.5, 0.0001));
      expect(await _samplePaint(tester, rect), start);
      observe();
      expect(imageConfigs, hasLength(2));
      expect(gestureConfigs, hasLength(1));
      expect(renderer.requests, hasLength(1));

      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pumpAndSettle();
      expect(_preview, findsNothing);
      await _open(tester, shaderDirectory: folder.path);
      expect(renderer.requests, hasLength(2));
      expect(_fraction(tester), closeTo(0.5, 0.0001));
      expect(await _samplePaint(tester, tester.getRect(_surface)), start);
      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pumpAndSettle();
      expect(_preview, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'Anime4K Settings without installed shaders shows only original',
    (tester) async {
      final renderer = _Renderer();
      await _mountSettings(tester, const Size(430, 910), renderer);
      await _open(tester, shaderDirectory: '');
      expect(_status('original'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('shader-preview-enhanced')),
        findsNothing,
      );
      final semantics = tester.widget<Semantics>(_adjust).properties;
      expect(semantics.label, 'الأصل');
      expect(semantics.value, isNull);
      expect(semantics.onIncrease, isNull);
      expect(renderer.requests, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
