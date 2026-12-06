import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/data/upscaling_preferences.dart';
import 'package:animewitcher/features/player/data/upscaling_preview_renderer.dart';
import 'package:animewitcher/features/player/presentation/widgets/anime4k_sample_preview.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import '../../../support/widget_completion.dart';

typedef _Call = ({UpscalingPreviewRequest request, bool Function() stale});

class _Renderer implements UpscalingPreviewRenderer {
  final calls = <_Call>[];
  FutureOr<UpscalingPreviewResult> Function(_Call)? respond;

  @override
  Future<UpscalingPreviewResult> render(
    UpscalingPreviewRequest request, {
    bool Function()? isCancelled,
  }) async {
    final call = (request: request, stale: isCancelled!);
    calls.add(call);
    return respond == null ? _pair(request) : await respond!(call);
  }
}

UpscalingPreviewResult _pair(UpscalingPreviewRequest request) {
  final size = request.nativeSize ? 22 : 44;
  Uint8List png(int r, int g) => img.encodePng(
    img.Image(width: size, height: size)..clear(img.ColorRgb8(r, g, 43)),
  );
  return UpscalingPreviewResult.available(
    originalPng: png(71, 34),
    enhancedPng: png(18, 83),
    width: size,
    height: size,
  );
}

Widget _sample({
  UpscalingEngine engine = UpscalingEngine.hybrid,
  Anime4kMode mode = Anime4kMode.a,
  Anime4kQuality quality = Anime4kQuality.s,
  String dir = '',
  int revision = 0,
  CunnyPreset preset = CunnyPreset.hybridDefault,
  bool native = false,
}) => Anime4kSamplePreview(
  engine: engine,
  mode: mode,
  quality: quality,
  shaderDirectory: dir,
  shaderRevision: revision,
  nvlPreset: preset,
  nativeSize: native,
  titleColor: Colors.white,
  bodyColor: Colors.white,
);

Widget _host(_Renderer r, Widget sample) => ProviderScope(
  overrides: [upscalingPreviewRendererProvider.overrideWithValue(r)],
  child: MaterialApp(home: Scaffold(body: sample)),
);

Finder _key(String s) => find.byKey(ValueKey('shader-preview-$s'));

Future<void> _ready(WidgetTester t, {required int px}) => pumpUntil(t, () {
  if (_key('enhanced').evaluate().isEmpty) return false;
  final images = t
      .widgetList<RawImage>(
        find.descendant(of: _key('surface'), matching: find.byType(RawImage)),
      )
      .toList();
  return images.length == 2 && images.every((f) => f.image?.width == px);
}, 'actual matched reference and enhanced frame at ${px}px');

void main() {
  testWidgets(
    'same swipe panel renders selected Hybrid; changes coalesce; native size ignores irrelevant tiers',
    (t) async {
      final r = _Renderer();
      await t.pumpWidget(_host(r, const SizedBox.shrink()));
      expect(r.calls, isEmpty);
      await t.pumpWidget(_host(r, _sample(mode: Anime4kMode.off)));
      await _ready(t, px: 44);
      expect(r.calls, hasLength(1));
      expect(r.calls.single.request.engine, UpscalingEngine.hybrid);
      expect(r.calls.single.request.sourceImageBytes.take(2), [0xff, 0xd8]);
      expect(r.calls.single.request.installedAnime4kPipeline, isNull);
      // The sample itself has no second engine/quality selector.
      expect(find.byType(ChoiceChip), findsNothing);
      final adjust = _key('adjust');
      Semantics slider() => t.widget<Semantics>(adjust);
      expect(slider().properties.value, '50%');
      expect(slider().properties.increasedValue, '60%');
      expect(slider().properties.decreasedValue, '40%');
      slider().properties.onIncrease!();
      await t.pump();
      expect(slider().properties.value, '60%');
      final bounds = t.getRect(_key('surface'));
      await t.tapAt(bounds.centerRight - const Offset(1, 0));
      await t.pump();
      expect(slider().properties.value, '98%');
      expect(slider().properties.onIncrease, isNull);
      await t.tapAt(bounds.centerLeft + const Offset(1, 0));
      await t.pump();
      expect(slider().properties.value, '2%');
      expect(slider().properties.onDecrease, isNull);
      await t.drag(_key('surface'), const Offset(80, 0));
      await t.pump();
      expect(r.calls, hasLength(1));

      await t.pumpWidget(_host(r, _sample(preset: CunnyPreset.performance)));
      expect(_key('enhanced'), findsNothing);
      await t.pumpWidget(_host(r, _sample(preset: CunnyPreset.balanced)));
      await t.pump(const Duration(milliseconds: 140));
      expect(r.calls, hasLength(1));
      await _ready(t, px: 44);
      expect(r.calls, hasLength(2));
      expect(r.calls.last.request.cunnyPreset, CunnyPreset.balanced);

      await t.pumpWidget(
        _host(r, _sample(native: true, preset: CunnyPreset.balanced)),
      );
      await _ready(t, px: 22);
      expect(r.calls, hasLength(3));
      expect(r.calls.last.request.nativeSize, isTrue);
      expect(find.text('Restore S'), findsOneWidget);
      expect(
        r.calls.every(
          (c) => identical(
            c.request.sourceImageBytes,
            r.calls.first.request.sourceImageBytes,
          ),
        ),
        isTrue,
      );
      await t.pumpWidget(
        _host(
          r,
          _sample(
            native: true,
            preset: CunnyPreset.ultraQuality,
            mode: Anime4kMode.bb,
            dir: '/irrelevant',
            revision: 3,
          ),
        ),
      );
      await t.pump(const Duration(milliseconds: 300));
      expect(r.calls, hasLength(3));
      expect(_key('enhanced'), findsOneWidget);
      await t.pumpWidget(_host(r, _sample(preset: CunnyPreset.balanced)));
      await _ready(t, px: 44);
      expect(
        r.calls,
        hasLength(3),
        reason: 'same selection reuses bounded local frames',
      );

      // Closing discards all frames; reopening does not inherit a stale sample.
      await t.pumpWidget(_host(r, const SizedBox.shrink()));
      await t.pumpWidget(_host(r, _sample(preset: CunnyPreset.balanced)));
      await _ready(t, px: 44);
      expect(r.calls, hasLength(4));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'installed Anime4K pipeline belongs to chosen folder, switches and invalidates on replacement',
    (t) async {
      final dir = Directory.systemTemp.createTempSync('aw-preview-installed-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/Anime4K_Restore_CNN_S.glsl')
        ..writeAsStringSync('//!DESC fixture A\n');
      final r = _Renderer();
      await t.pumpWidget(
        _host(
          r,
          _sample(
            dir: dir.path,
            engine: UpscalingEngine.anime4k,
            quality: Anime4kQuality.m,
          ),
        ),
      );
      await _ready(t, px: 44);
      final first = r.calls.single.request;
      expect(first.anime4kShaderDirectory, dir.path);
      expect(first.anime4kMode, Anime4kMode.a);
      expect(first.anime4kQuality, Anime4kQuality.m);
      expect(first.installedAnime4kPipeline!.files, [
        'Anime4K_Restore_CNN_S.glsl',
      ]);
      expect(first.installedAnime4kPipeline!.value, file.path);
      expect(first.installedAnime4kPipeline!.pipelineHash, isNotEmpty);

      await t.pumpWidget(_host(r, _sample(preset: CunnyPreset.quality)));
      await _ready(t, px: 44);
      expect(r.calls.last.request.engine, UpscalingEngine.hybrid);
      expect(r.calls.last.request.cunnyPreset, CunnyPreset.quality);
      expect(r.calls.last.request.installedAnime4kPipeline, isNull);
      file.writeAsStringSync('//!DESC corrected fixture\n');
      await t.pumpWidget(
        _host(
          r,
          _sample(
            dir: dir.path,
            engine: UpscalingEngine.anime4k,
            revision: 1,
            quality: Anime4kQuality.m,
          ),
        ),
      );
      await _ready(t, px: 44);
      expect(
        r.calls.last.request.installedAnime4kPipeline!.pipelineHash,
        isNot(first.installedAnime4kPipeline!.pipelineHash),
      );
      expect(r.calls, hasLength(3));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'stale or cancelled render cannot relabel a frame or touch a disposed panel',
    (t) async {
      final r = _Renderer();
      final pending = Completer<UpscalingPreviewResult>();
      r.respond = (_) => pending.future;
      await t.pumpWidget(_host(r, _sample()));
      await pumpUntil(t, () => r.calls.length == 1, 'first rendering');
      await t.pumpWidget(_host(r, _sample(preset: CunnyPreset.quality)));
      expect(r.calls.single.stale(), isTrue);
      expect(_key('enhanced'), findsNothing);
      await t.pump(const Duration(milliseconds: 200));
      expect(r.calls, hasLength(1), reason: 'one rendering session in flight');

      // Choosing an unconfigured Anime4K pack must show the original, not the
      // old Hybrid result or a substitute bundle sold as installed shaders.
      await t.pumpWidget(_host(r, _sample(engine: UpscalingEngine.anime4k)));
      pending.complete(_pair(r.calls.single.request));
      await pumpUntil(
        t,
        () => _key('state-original').evaluate().isNotEmpty,
        'installed-shader fallback',
      );
      expect(_key('enhanced'), findsNothing);
      expect(find.text('Hybrid'), findsNothing);
      expect(r.calls, hasLength(1));

      final closing = Completer<UpscalingPreviewResult>();
      r.respond = (_) => closing.future;
      await t.pumpWidget(_host(r, _sample(native: true)));
      await pumpUntil(t, () => r.calls.length == 2, 'new render');
      await t.pumpWidget(_host(r, const SizedBox.shrink()));
      expect(r.calls.last.stale(), isTrue);
      closing.complete(_pair(r.calls.last.request));
      await t.pump();
      expect(_key('enhanced'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'unavailable renders show only the original; retry uses the current engine',
    (t) async {
      final r = _Renderer()
        ..respond = (_) => const UpscalingPreviewResult.unavailable(
          UpscalingPreviewUnavailable.failed,
        );
      await t.pumpWidget(_host(r, _sample()));
      await pumpUntil(
        t,
        () => _key('state-unavailable').evaluate().isNotEmpty,
        'failed state',
      );
      expect(_key('enhanced'), findsNothing);
      expect(find.text('Hybrid'), findsNothing);
      expect(find.byType(Image), findsOneWidget);
      r.respond = null;
      await t.tap(_key('retry'));
      await t.pump();
      await _ready(t, px: 44);
      expect(r.calls, hasLength(2));
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'unsupported or malformed output never masquerades as a working shader',
    (t) async {
      final r = _Renderer()
        ..respond = (_) => const UpscalingPreviewResult.unavailable(
          UpscalingPreviewUnavailable.unsupported,
        );
      await t.pumpWidget(_host(r, _sample()));
      await pumpUntil(
        t,
        () => _key('state-unavailable').evaluate().isNotEmpty,
        'unsupported',
      );
      expect(_key('retry'), findsNothing);
      expect(_key('enhanced'), findsNothing);
      r.respond = (_) => UpscalingPreviewResult.available(
        originalPng: Uint8List(1),
        enhancedPng: Uint8List(0),
        width: 9999,
        height: 0,
      );
      await t.pumpWidget(_host(r, _sample(preset: CunnyPreset.balanced)));
      await pumpUntil(
        t,
        () => _key('retry').evaluate().isNotEmpty,
        'invalid result',
      );
      expect(_key('enhanced'), findsNothing);
      expect(find.byType(Image), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
