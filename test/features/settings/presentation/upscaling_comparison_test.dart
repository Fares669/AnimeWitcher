import 'dart:async';
import 'dart:typed_data';

import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/data/upscaling_preferences.dart';
import 'package:animewitcher/features/player/data/upscaling_preview_renderer.dart';
import 'package:animewitcher/features/settings/presentation/widgets/upscaling_comparison.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import '../../../support/widget_completion.dart';

const _defaultPreview = UpscalingComparisonDialog(
  initialEngine: UpscalingEngine.off,
  anime4kMode: Anime4kMode.off,
  anime4kQuality: Anime4kQuality.m,
  nvlPreset: CunnyPreset.balanced,
  dsPreset: CunnyPreset.quality,
);

typedef _Call = ({UpscalingPreviewRequest request, bool Function() cancelled});

class _Renderer implements UpscalingPreviewRenderer {
  final calls = <_Call>[];
  FutureOr<UpscalingPreviewResult> Function(_Call)? respond;

  @override
  Future<UpscalingPreviewResult> render(
    UpscalingPreviewRequest request, {
    bool Function()? isCancelled,
  }) async {
    final call = (request: request, cancelled: isCancelled!);
    calls.add(call);
    final answer = respond;
    return answer == null ? pair(request) : await answer(call);
  }
}

UpscalingPreviewResult pair(UpscalingPreviewRequest request) {
  final size = request.nativeSize ? 32 : 64;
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

Widget host(_Renderer renderer, Widget preview) => ProviderScope(
  overrides: [upscalingPreviewRendererProvider.overrideWithValue(renderer)],
  child: MaterialApp(
    locale: const Locale('ar'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: preview),
  ),
);

Finder key(String name) => find.byKey(ValueKey('preview-$name'));
Finder inSample(Type type) =>
    find.descendant(of: key('image-drag'), matching: find.byType(type));

Future<void> pick(WidgetTester tester, String name) async {
  final target = key(name);
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await tester.pump();
}

Future<void> waitForCalls(WidgetTester tester, _Renderer renderer, int count) =>
    pumpUntil(
      tester,
      () => renderer.calls.length >= count,
      '$count render calls',
    );

Future<void> ready(WidgetTester tester, {int? width}) async {
  await pumpUntil(tester, () {
    if (key('divider').evaluate().isEmpty) return false;
    final rendered = tester.widgetList<RawImage>(inSample(RawImage)).toList();
    return rendered.length == 2 &&
        rendered.every(
          (r) => r.image != null && (width == null || r.image!.width == width),
        );
  }, 'both comparison textures decoded');
}

void main() {
  testWidgets(
    'on-demand single source; debounce actual engine and preset before rendering',
    (tester) async {
      final renderer = _Renderer();
      await tester.pumpWidget(host(renderer, const SizedBox()));
      await tester.pump();
      expect(renderer.calls, isEmpty);

      await tester.pumpWidget(host(renderer, _defaultPreview));
      expect(key('state-loading'), findsOneWidget);
      expect(key('divider'), findsNothing);
      await ready(tester, width: 64);
      expect(renderer.calls, hasLength(1));
      final initial = renderer.calls.single.request;
      expect(initial.engine, UpscalingEngine.anime4k);
      expect(initial.anime4kMode, Anime4kMode.a);
      expect(initial.anime4kQuality, Anime4kQuality.m);
      expect(initial.sourceImageBytes.take(2), [0xff, 0xd8]);

      await pick(tester, 'mode-bb');
      await pick(tester, 'quality-ul');
      await tester.pump(const Duration(milliseconds: 149));
      expect(renderer.calls, hasLength(1));
      expect(key('state-loading'), findsOneWidget);
      expect(key('divider'), findsNothing);
      await ready(tester);
      expect(renderer.calls, hasLength(2));
      expect(renderer.calls.last.request.anime4kMode, Anime4kMode.bb);
      expect(renderer.calls.last.request.anime4kQuality, Anime4kQuality.ul);

      await pick(tester, 'engine-hybrid');
      await pick(tester, 'preset-ultraPerformance');
      await ready(tester);
      expect(renderer.calls, hasLength(3));
      expect(renderer.calls.last.request.engine, UpscalingEngine.hybrid);
      expect(
        renderer.calls.last.request.cunnyPreset,
        CunnyPreset.ultraPerformance,
      );

      await pick(tester, 'engine-cunnyDs');
      await pick(tester, 'preset-balanced');
      await pick(tester, '1x');
      for (final (option, label) in const [
        (CunnyDsSharpness.original, 'بدون'),
        (CunnyDsSharpness.light, 'خفيفة'),
        (CunnyDsSharpness.medium, 'متوسطة'),
        (CunnyDsSharpness.strong, 'قوية'),
        (CunnyDsSharpness.veryStrong, 'قوية جدًا'),
      ]) {
        final button = tester.widget<ChoiceChip>(
          key('sharpness-${option.name}'),
        );
        expect((button.label as Text).data, label);
        expect(button.selected, option == CunnyDsSharpness.original);
      }
      await pick(tester, 'sharpness-strong');
      await pick(tester, 'sharpness-veryStrong');
      await ready(tester, width: 32);
      expect(renderer.calls, hasLength(4));
      final ds = renderer.calls.last.request;
      expect(ds.engine, UpscalingEngine.cunnyDs);
      expect(ds.cunnyPreset, CunnyPreset.balanced);
      expect(ds.nativeSize, isTrue);
      expect(ds.sharpness, CunnyDsSharpness.veryStrong);
      expect(
        renderer.calls.every(
          (call) => identical(
            call.request.sourceImageBytes,
            initial.sourceImageBytes,
          ),
        ),
        isTrue,
      );

      await pick(tester, 'engine-hybrid');
      await ready(tester, width: 32);
      expect(renderer.calls, hasLength(5));
      expect(renderer.calls.last.request.nativeSize, isTrue);
      expect(find.text('Anime4K Restore CNN S'), findsOneWidget);
      expect(key('sharpness-veryStrong'), findsNothing);
      expect(key('preset-ultraPerformance'), findsNothing);
      // All families keep the same framing; 2× reuses the previously tested pair.
      await pick(tester, '2x');
      await ready(tester, width: 64);
      expect(renderer.calls, hasLength(5));
      expect(
        find.text('Anime4K Restore CNN S → CuNNy2 veryfast NVL'),
        findsOneWidget,
      );
      await pick(tester, 'engine-cunnyDs');
      await ready(tester, width: 64);
      expect(renderer.calls, hasLength(6));
      expect(renderer.calls.last.request.nativeSize, isFalse);
      expect(
        renderer.calls.last.request.sharpness,
        CunnyDsSharpness.veryStrong,
      );
      await pick(tester, '1x');
      await ready(tester, width: 32);
      expect(
        renderer.calls,
        hasLength(6),
        reason: 'cached native DS at its exact strength',
      );
      await pick(tester, '2x');
      await pick(tester, 'sharpness-original');
      await ready(tester, width: 64);
      expect(renderer.calls, hasLength(7));
      expect(renderer.calls.last.request.engine, UpscalingEngine.cunnyDs);
      expect(renderer.calls.last.request.sharpness, CunnyDsSharpness.original);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Hybrid and DS share comparison size but never sharpness or model presets',
    (tester) async {
      final renderer = _Renderer();
      await tester.pumpWidget(
        host(
          renderer,
          const UpscalingComparisonDialog(
            initialEngine: UpscalingEngine.cunnyDs,
            anime4kMode: Anime4kMode.a,
            anime4kQuality: Anime4kQuality.s,
            dsPreset: CunnyPreset.balanced,
            nvlPreset: CunnyPreset.quality,
            dsSharpness: CunnyDsSharpness.veryStrong,
            initialNativeSize: true,
          ),
        ),
      );
      await ready(tester, width: 32);
      await pick(tester, 'engine-hybrid');
      await ready(tester, width: 32);
      expect(renderer.calls.last.request.nativeSize, isTrue);
      expect(key('preset-quality'), findsNothing);
      await pick(tester, '2x');
      await ready(tester, width: 64);
      final req = renderer.calls.last.request;
      expect(req.engine, UpscalingEngine.hybrid);
      expect(req.nativeSize, isFalse);
      expect(req.sharpness, CunnyDsSharpness.original);
      expect(req.cunnyPreset, CunnyPreset.quality);
      expect(key('sharpness-veryStrong'), findsNothing);
      for (final preset in CunnyPreset.values) {
        expect(key('preset-${preset.name}'), findsOneWidget);
      }
      await pick(tester, 'preset-balanced');
      await ready(tester, width: 64);
      expect(renderer.calls.last.request.cunnyPreset, CunnyPreset.balanced);
      await pick(tester, 'preset-ultraPerformance');
      await ready(tester, width: 64);
      expect(
        renderer.calls.last.request.cunnyPreset,
        CunnyPreset.ultraPerformance,
      );
      await pick(tester, 'preset-quality');
      await ready(tester, width: 64);
      await pick(tester, '1x');
      await ready(tester, width: 32);
      await pick(tester, 'engine-cunnyDs');
      await ready(tester, width: 32);
      await pick(tester, 'engine-hybrid');
      await ready(tester, width: 32);
      await pick(tester, '2x');
      await ready(tester, width: 64);
      expect(renderer.calls, hasLength(5));
      expect(tester.widget<ChoiceChip>(key('preset-quality')).selected, isTrue);
    },
  );

  testWidgets(
    'native Hybrid cache ignores the NVL tier, DS sharpness and Anime4K modes',
    (tester) async {
      final renderer = _Renderer();
      Widget build(
        CunnyPreset tier,
        CunnyDsSharpness strength,
        Anime4kMode mode,
      ) => host(
        renderer,
        UpscalingComparisonDialog(
          initialEngine: UpscalingEngine.hybrid,
          initialNativeSize: true,
          anime4kMode: mode,
          anime4kQuality: Anime4kQuality.s,
          nvlPreset: tier,
          dsPreset: CunnyPreset.quality,
          dsSharpness: strength,
        ),
      );
      await tester.pumpWidget(
        build(CunnyPreset.balanced, CunnyDsSharpness.strong, Anime4kMode.b),
      );
      await ready(tester, width: 32);
      expect(find.text('Anime4K Restore CNN S'), findsOneWidget);
      await tester.pumpWidget(
        build(CunnyPreset.performance, CunnyDsSharpness.light, Anime4kMode.c),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(renderer.calls, hasLength(1));
      expect(key('preset-performance'), findsNothing);
      await pick(tester, '2x');
      await ready(tester, width: 64);
      expect(renderer.calls, hasLength(2));
      expect(renderer.calls.last.request.cunnyPreset, CunnyPreset.performance);
      expect(
        find.text('Anime4K Restore CNN S → CuNNy2 faster NVL'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'new selection drains canceled work and never displays stale pixels',
    (tester) async {
      final jobs = <Completer<UpscalingPreviewResult>>[];
      final renderer = _Renderer()
        ..respond = (_) {
          final gate = Completer<UpscalingPreviewResult>();
          jobs.add(gate);
          return gate.future;
        };
      await tester.pumpWidget(host(renderer, _defaultPreview));
      await waitForCalls(tester, renderer, 1);
      expect(renderer.calls.first.cancelled(), isFalse);

      await pick(tester, 'engine-hybrid');
      await tester.pump(const Duration(milliseconds: 160));
      expect(
        renderer.calls,
        hasLength(1),
        reason: 'canceled render still owes teardown',
      );
      final stale = renderer.calls.first;
      expect(stale.cancelled(), isTrue);
      jobs[0].complete(pair(stale.request));
      await waitForCalls(tester, renderer, 2);
      expect(key('state-loading'), findsOneWidget);
      expect(key('divider'), findsNothing);
      final active = renderer.calls[1];
      expect(active.request.engine, UpscalingEngine.hybrid);
      jobs[1].complete(pair(active.request));
      await ready(tester);
      await pick(tester, 'engine-anime4k');
      await waitForCalls(tester, renderer, 3);
      expect(
        renderer.calls.last.request.engine,
        UpscalingEngine.anime4k,
        reason: 'stale result was not cached',
      );
      await tester.pumpWidget(const SizedBox());
      expect(renderer.calls.last.cancelled(), isTrue);
      jobs[2].complete(pair(renderer.calls.last.request));
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'RTL wipe and image drag do not rebuild or rerender the comparison',
    (tester) async {
      final renderer = _Renderer();
      await tester.pumpWidget(host(renderer, _defaultPreview));
      await ready(tester);
      final cache = PaintingBinding.instance.imageCache;
      final config = createLocalImageConfiguration(
        tester.element(inSample(Image).first),
      );
      final before = tester.widgetList<Image>(inSample(Image)).toList();
      expect(before.every((w) => w.image is MemoryImage), isTrue);
      final cacheKeys = [
        for (final w in before) await w.image.obtainKey(config),
      ];
      double fraction() => tester.widget<Slider>(key('divider')).value;
      for (final (name, value) in [('original', 1.0), ('processed', 0.0)]) {
        await pick(tester, name);
        expect(fraction(), value);
        final after = tester.widgetList<Image>(inSample(Image)).toList();
        expect(
          identical(before.first, after.first) &&
              identical(before.last, after.last),
          isTrue,
        );
      }
      await tester.ensureVisible(key('image-drag'));
      await tester.pump();
      final rect = tester.getRect(key('image-drag'));
      await tester.dragFrom(
        Offset(rect.left + rect.width * .2, rect.center.dy),
        Offset(rect.width * .4, 0),
      );
      await tester.pump();
      expect(fraction(), closeTo(.6, .015));
      expect(renderer.calls, hasLength(1));
      await pick(tester, 'engine-cunnyDs');
      await ready(tester);
      expect(
        fraction(),
        closeTo(.6, .015),
        reason: 'same wipe position across effects',
      );
      final newKey = await tester
          .widget<Image>(inSample(Image).first)
          .image
          .obtainKey(config);
      expect(cacheKeys.every((k) => cache.statusForKey(k).untracked), isTrue);
      expect(cache.statusForKey(newKey).live, isTrue);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await pumpUntil(
        tester,
        () => cache.statusForKey(newKey).untracked,
        'route-only texture eviction',
      );
    },
  );

  testWidgets(
    'cache evicts oldest pair, independent of slider or parenting rebuilds',
    (tester) async {
      final renderer = _Renderer();
      await tester.pumpWidget(host(renderer, _defaultPreview));
      await ready(tester);
      for (final mode in ['b', 'c', 'aa', 'bb', 'ca']) {
        await pick(tester, 'mode-$mode');
        await ready(tester);
      }
      expect(renderer.calls, hasLength(6));
      await pick(tester, 'mode-c');
      await ready(tester);
      expect(renderer.calls, hasLength(6));
      await pick(tester, 'mode-a');
      await ready(tester);
      expect(renderer.calls, hasLength(7));
      await tester.pumpWidget(host(renderer, _defaultPreview));
      await tester.pump(const Duration(milliseconds: 500));
      expect(renderer.calls, hasLength(7));
    },
  );

  testWidgets(
    'shows only original on unsupported or failed render, and retries failures',
    (tester) async {
      final renderer = _Renderer()
        ..respond = (call) => switch (call.request.engine) {
          UpscalingEngine.anime4k => const UpscalingPreviewResult.unavailable(
            UpscalingPreviewUnavailable.unsupported,
          ),
          _ => throw StateError('preview failed'),
        };
      await tester.pumpWidget(host(renderer, _defaultPreview));
      await pumpUntil(
        tester,
        () => key('state-unsupported').evaluate().isNotEmpty,
        'unsupported message',
      );
      expect(inSample(Image), findsOneWidget);
      expect(key('divider'), findsNothing);

      await pick(tester, 'engine-hybrid');
      await pumpUntil(
        tester,
        () => key('state-failed').evaluate().isNotEmpty,
        'failed message',
      );
      expect(inSample(Image), findsOneWidget);
      expect(key('divider'), findsNothing);
      renderer.respond = (call) => pair(call.request);
      await pick(tester, 'retry');
      await ready(tester);
      expect(renderer.calls, hasLength(3));
      expect(key('state-failed'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'embedded external DS fields and same-directory shader revision rerender only when applicable',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final renderer = _Renderer();
      Widget embedded(
        UpscalingEngine engine,
        CunnyPreset ds, {
        int revision = 0,
      }) => host(
        renderer,
        SingleChildScrollView(
          child: UpscalingComparisonDialog(
            initialEngine: engine,
            nvlPreset: CunnyPreset.quality,
            dsPreset: ds,
            anime4kMode: Anime4kMode.ca,
            anime4kQuality: Anime4kQuality.l,
            embedded: true,
            dsSharpness: CunnyDsSharpness.light,
            initialNativeSize: engine == UpscalingEngine.cunnyDs,
            anime4kShaderDirectory: '/verified-shaders',
            anime4kShaderRevision: revision,
          ),
        ),
      );
      await tester.pumpWidget(
        embedded(UpscalingEngine.hybrid, CunnyPreset.performance),
      );
      await ready(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(renderer.calls.last.request.cunnyPreset, CunnyPreset.quality);
      expect(renderer.calls.last.request.anime4kShaderDirectory, isNull);

      await tester.pumpWidget(
        embedded(UpscalingEngine.cunnyDs, CunnyPreset.ultraQuality),
      );
      await ready(tester, width: 32);
      final req = renderer.calls.last.request;
      expect(req.engine, UpscalingEngine.cunnyDs);
      expect(req.nativeSize, isTrue);
      expect(req.sharpness, CunnyDsSharpness.light);
      expect(req.cunnyPreset, CunnyPreset.ultraQuality);

      await tester.pumpWidget(
        embedded(UpscalingEngine.anime4k, CunnyPreset.ultraQuality),
      );
      await ready(tester, width: 64);
      expect(
        renderer.calls.last.request.anime4kShaderDirectory,
        '/verified-shaders',
      );
      expect(renderer.calls.last.request.anime4kMode, Anime4kMode.ca);
      expect(renderer.calls, hasLength(3));
      await tester.pumpWidget(
        embedded(
          UpscalingEngine.anime4k,
          CunnyPreset.ultraQuality,
          revision: 1,
        ),
      );
      await ready(tester, width: 64);
      expect(renderer.calls, hasLength(4));
      expect(tester.takeException(), isNull);
    },
  );
}
