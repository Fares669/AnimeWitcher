import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/features/player/data/cunny_model_assets.dart';
import 'package:animewitcher/features/player/data/cunny_model_profiles.dart';
import 'package:animewitcher/features/player/data/cunny_mpv_backend.dart';
import 'package:animewitcher/features/player/data/cunny_pass_evidence.dart';
import 'package:animewitcher/features/player/data/upscaling_preferences.dart';
import 'package:animewitcher/features/player/data/hybrid_mpv_shader.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _Bundle extends CachingAssetBundle {
  final reads = <String>[];
  String? corrupt;
  @override
  Future<ByteData> load(String key) async {
    reads.add(key);
    final raw = await File(key).readAsBytes();
    if (key == corrupt) raw[0] ^= 1;
    return ByteData.sublistView(raw);
  }
}

class _Mpv {
  String vo = 'gpu',
      context = 'auto',
      value = '',
      telemetry = '',
      dumb = 'auto';
  bool accept = true;
  final writes = <String>[];
  int loads = 0;
  bool? legacy;
  Future<String> get(String k) async => switch (k) {
    'current-vo' => vo,
    'current-gpu-context' => context,
    'gpu-dumb-mode' => dumb,
    'glsl-shaders' => accept ? value : '',
    'vo-passes' => telemetry,
    _ => throw ArgumentError(k),
  };
  Future<void> set(String k, String v) async {
    expect(k, 'glsl-shaders');
    value = v;
    writes.add(v);
  }

  Future<String> hybridAsset(
    CunnyPreset p, {
    required bool legacyGl,
    required bool nativeSize,
    String? colorMatrix,
    String? colorRange,
  }) async {
    loads++;
    legacy = legacyGl;
    return nativeSize
        ? '/tmp/Hybrid-RestoreS.glsl'
        : '/tmp/Hybrid-${cunnyAssetStem(p)}.glsl';
  }

  String evidence(CunnyPreset p, {int last = 34, bool nativeSize = false}) =>
      jsonEncode({
        'fresh': [
          for (final n in hybridRequiredPasses(p, nativeSize: nativeSize))
            {'desc': 'user shader: $n (luma)', 'last': last, 'count': 4},
        ],
        'redraw': <Object>[],
      });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const preset = CunnyPreset.performance;

  test('Hybrid 1x verifies Restore S, loads no weights and repairs competing caches', () async {
    final temp = await Directory.systemTemp.createTemp('hybrid-offline-');
    addTearDown(() => temp.delete(recursive: true));
    final bundle = _Bundle();
    final assets = HybridShaderAssets(bundle: bundle, cache: () async => temp);
    expect(bundle.reads, isEmpty);
    final raw = File(await assets.restore());
    expect(
      await raw.readAsBytes(),
      await File(hybridRestoreAsset).readAsBytes(),
    );
    final native = await Future.wait([
      for (final p in CunnyPreset.values)
        assets.shader(p, legacyGl: true, nativeSize: true),
    ]);
    expect(native.toSet(), hasLength(1));
    expect(bundle.reads.toSet(), {hybridRestoreAsset});
    final file = File(native.first);
    final source = await file.readAsString();
    expect(source, isNot(contains('//!COMPUTE')));
    expect(source, isNot(contains(' : out-shuffle')));
    expect(source, contains('Permission is hereby granted'));
    expect(
      RegExp(
        r'^//!DESC (.+)$',
        multiLine: true,
      ).allMatches(source).map((m) => m[1]),
      orderedEquals(hybridRequiredPasses(preset, nativeSize: true)),
    );
    await file.writeAsString('corrupted');
    await Future.wait(
      List.generate(
        4,
        (_) => assets.shader(preset, legacyGl: false, nativeSize: true),
      ),
    );
    expect(await file.readAsString(), source);
    await raw.writeAsString('corrupted');
    await assets.restore();
    expect(
      await raw.readAsBytes(),
      await File(hybridRestoreAsset).readAsBytes(),
    );
    bundle.corrupt = hybridRestoreAsset;
    await expectLater(assets.restore(), throwsFormatException);
    await expectLater(
      assets.shader(preset, legacyGl: true, nativeSize: true),
      throwsFormatException,
    );
  });

  test('post-Restore NVL keeps all stages, guards, weights and exact full/limited-color contracts', () async {
    final temp = await Directory.systemTemp.createTemp('hybrid-chain-');
    addTearDown(() => temp.delete(recursive: true));
    final assets = HybridShaderAssets(
      bundle: _Bundle(),
      cache: () async => temp,
    );
    final restore = await File(hybridRestoreAsset).readAsString();
    final weights = RegExp(r'^\s*r\d+\s*\+=.*$', multiLine: true);
    for (final p in CunnyPreset.values) {
      final original = await File(
        'assets/cunny/nvl/float/${cunnyAssetStem(p)}.glsl',
      ).readAsString();
      final paths = <String>{};
      for (final matrix in ['bt.601', 'bt.709']) {
        for (final range in ['full', 'limited']) {
          final path = await assets.shader(
            p,
            legacyGl: true,
            nativeSize: false,
            colorMatrix: matrix,
            colorRange: range,
          );
          paths.add(path);
          final chain = await File(path).readAsString();
          expect(
            RegExp(
              r'^//!DESC (.+)$',
              multiLine: true,
            ).allMatches(chain).map((m) => m[1]),
            orderedEquals(hybridRequiredPasses(p, nativeSize: false)),
          );
          expect(chain, contains('GNU Lesser General'));
          expect(chain, isNot(contains('//!HOOK LUMA')));
          final guard =
              '//!WHEN OUTPUT.w MAIN.w / 1.3 > OUTPUT.h MAIN.h / 1.3 > *';
          expect(
            guard.allMatches(chain),
            hasLength(cunny2UpstreamPasses(p).length),
          );
          expect(
            weights.allMatches(chain).map((m) => m[0]),
            orderedEquals(weights.allMatches(original).map((m) => m[0])),
          );
          if (hybridUsesLuma(p)) {
            expect(
              chain,
              contains(
                matrix == 'bt.601'
                    ? 'vec3(0.299, 0.587, 0.114)'
                    : 'vec3(0.2126, 0.7152, 0.0722)',
              ),
            );
            expect(chain.contains('16.0 / 255.0'), range == 'limited');
            expect(chain.contains('219.0 / 255.0'), range == 'limited');
            // No intermediate RGB/luma conversion passes or 2x luma texture.
            expect('//!COMPUTE '.allMatches(chain), hasLength(4));
            expect(chain, contains('vec3(float(r0.w)'));
            expect(
              () => buildHybridShaderSource(
                restore,
                preset: p,
                nvl: original,
                colorMatrix: 'unknown',
                colorRange: range,
              ),
              throwsFormatException,
            );
            expect(
              () => buildHybridShaderSource(
                restore,
                preset: p,
                nvl: original,
                colorMatrix: matrix,
                colorRange: 'unknown',
              ),
              throwsFormatException,
            );
          } else {
            expect(chain, endsWith(cunnyLegacyGlSource(original)));
          }
        }
      }
      expect(paths, hasLength(hybridUsesLuma(p) ? 4 : 1));
      expect(
        () => buildHybridShaderSource(
          restore,
          preset: p,
          nvl: original.replaceFirst('1.3 >', '1.2 >'),
          colorMatrix: 'bt.601',
          colorRange: 'full',
        ),
        throwsFormatException,
      );
    }
  });

  test('never infer compute or DP4A from OS, gpu-api or requested context', () {
    for (final vo in ['null', 'mediacodec_embed', 'xv', 'metal', '']) {
      expect(cunnyGlslRoute(vo, 'winvk', 'no'), CunnyGlslRoute.unsupported);
    }
    expect(
      cunnyGlslRoute('gpu-next', 'winvk', 'yes'),
      CunnyGlslRoute.unsupported,
    );
    expect(
      cunnyGlslRoute('gpu-next', 'winvk', 'auto'),
      CunnyGlslRoute.vulkanFloat,
    );
    for (final ctx in ['auto', 'win', 'd3d11', 'vulkan', 'x11']) {
      expect(
        cunnyGlslRoute('gpu-next', ctx, 'auto'),
        CunnyGlslRoute.portableFp32,
      );
    }
    expect(
      cunnyGlslRoute('libmpv', 'winvk', 'auto'),
      CunnyGlslRoute.portableFp32,
    );
  });

  test(
    'unsupported VO never reads assets or changes unrelated options',
    () async {
      final m = _Mpv()..vo = 'null';
      final b = CunnyMpvBackend(hybridShader: m.hybridAsset);
      expect(
        await b.apply(
          getProperty: m.get,
          setProperty: m.set,
          preset: preset,
          isCurrent: () => true,
        ),
        isFalse,
      );
      expect(m.loads, 0);
      expect(m.writes, isEmpty);
    },
  );

  test('property echo without measured fresh passes falls back', () async {
    final m = _Mpv()..telemetry = '{"fresh":[],"redraw":[]}';
    final b = CunnyMpvBackend(
      hybridShader: m.hybridAsset,
      admissionWindow: const Duration(milliseconds: 1),
    );
    expect(
      await b.apply(
        getProperty: m.get,
        setProperty: m.set,
        preset: preset,
        isCurrent: () => true,
      ),
      isFalse,
    );
    expect(m.writes, [contains('NVL.glsl'), '']);
  });

  test(
    'accepted pass set -> active; clear removes only owned shader property',
    () async {
      final m = _Mpv();
      m.telemetry = m.evidence(preset);
      final b = CunnyMpvBackend(hybridShader: m.hybridAsset);
      expect(
        await b.apply(
          getProperty: m.get,
          setProperty: m.set,
          preset: preset,
          isCurrent: () => true,
        ),
        isTrue,
      );
      expect(m.legacy, isTrue);
      expect(m.writes.length, 1);
      await b.clear(setProperty: m.set);
      expect(m.writes.last, '');
    },
  );

  test('wrong path readback disqualifies even when renderer reports old same-model telemetry', () async {
    final m = _Mpv()..accept = false;
    m.telemetry = m.evidence(preset);
    final b = CunnyMpvBackend(hybridShader: m.hybridAsset);
    expect(
      await b.apply(
        getProperty: m.get,
        setProperty: m.set,
        preset: preset,
        isCurrent: () => true,
      ),
      isFalse,
    );
    expect(m.writes.last, '');
  });

  test('stale extraction cannot replace newer engine', () async {
    final m = _Mpv();
    var live = true;
    final b = CunnyMpvBackend(
      hybridShader:
          (
            p, {
            required legacyGl,
            required nativeSize,
            colorMatrix,
            colorRange,
          }) async {
            live = false;
            return '/old/late.glsl';
          },
    );
    expect(
      await b.apply(
        getProperty: m.get,
        setProperty: m.set,
        preset: preset,
        isCurrent: () => live,
      ),
      isFalse,
    );
    expect(m.writes, isEmpty);
  });

  test('telemetry needs all exact labels and positive durations, not just redraw or partial', () {
    final m = _Mpv();
    final labels = hybridRequiredPasses(preset, nativeSize: false);
    expect(cunnyTimedPasses(m.evidence(preset), labels), isTrue);
    for (final value in [
      'registered CuNNy',
      '[]',
      '{}',
      m.evidence(preset, last: 0),
      m.evidence(CunnyPreset.balanced),
      m.evidence(preset).replaceAll(' : conv1 (', ' : conv10 ('),
      m.evidence(preset).replaceFirst('"fresh":', '"other":'),
    ]) {
      expect(cunnyTimedPasses(value, labels), isFalse);
    }
  });

  test('optional line proof is exact, positively timed and BEFORE Restore/NVL', () {
    for (final native in [true,false]) {
      final all = hybridRequiredPasses(preset, nativeSize: native, withAdaptiveLines: true).toList();
      final line = all.first;
      expect(line,'AW-Adaptive-Lines-v1');
      final chain = all.sublist(1);
      bool accepts(Iterable<String> order) {
        final trace = CunnyTraceEvidence(all.toSet());
        for (final label in order) {
          trace.record(prefix:'libmpv_render',level:70,
            line:"pass 'user shader: $label (rgb)': last 10us avg 10us peak 10us");
        }
        return trace.accepted;
      }
      expect(accepts(all),isTrue);
      expect(accepts(chain),isFalse);
      expect(accepts([...chain,line]),isFalse);
      expect(accepts(['${line}0',...chain]),isFalse);
    }
  });

  test('legacy mpv compilation failure still lists passes but cannot pass admission', () {
    final labels = hybridRequiredPasses(preset, nativeSize: false);
    final witness = CunnyTraceEvidence(labels);
    for (final stage in labels) {
      witness.record(
        prefix: 'libmpv_render',
        level: 70,
        line: "pass 'user shader: $stage (luma)': last 0us avg 0us peak 0us",
      );
    }
    expect(witness.accepted, isFalse);
    for (final stage in labels) {
      witness.record(
        prefix: 'libmpv_render',
        level: 70,
        line:
            "pass 'user shader: $stage (luma)': last 311us avg 312us peak 340us",
      );
    }
    expect(witness.accepted, isTrue);
    witness.record(
      prefix: 'libmpv_render',
      level: 20,
      line: 'could not compile',
    );
    expect(witness.accepted, isFalse);
  });

  test('Hybrid requires both complete networks in order and distinct native-only proof', () async {
    const nvlPreset = CunnyPreset.ultraQuality;
    final labels = hybridRequiredPasses(nvlPreset, nativeSize: false);
    expect(labels, hasLength(10));
    expect(
      labels,
      containsAll([
        'CuNNy-4x16-NVL : in (3x16)',
        'CuNNy-4x16-NVL : out-shuffle (16x12)',
      ]),
    );
    String metrics(Iterable<String> names) => jsonEncode({
      'fresh': [
        for (final name in names)
          {'desc': 'user shader: $name (main)', 'last': 32, 'count': 3},
      ],
    });
    final mpv = _Mpv();
    final backend = CunnyMpvBackend(
      hybridShader: mpv.hybridAsset,
      admissionWindow: const Duration(milliseconds: 5),
    );
    Future<bool> apply({bool native = false}) => backend.apply(
      getProperty: mpv.get,
      setProperty: mpv.set,
      preset: nvlPreset,
      nativeSize: native,
      isCurrent: () => true,
    );
    for (final bad in [
      mpv.evidence(nvlPreset, nativeSize: true),
      metrics(hybridRequiredPasses(CunnyPreset.quality, nativeSize: false)),
      metrics(hybridRequiredPasses(CunnyPreset.balanced, nativeSize: false)),
      metrics(labels.skip(1)),
      metrics(cunny2UpstreamPasses(nvlPreset)),
      metrics(labels.take(4)),
      metrics([...labels.skip(4), ...labels.take(4)]),
      metrics([...labels].reversed),
      metrics(labels).replaceFirst('(16x12)', '(16x4)'),
      metrics(labels).replaceFirst('conv1 ', 'conv10 '),
    ]) {
      mpv.telemetry = bad;
      expect(await apply(), isFalse);
      expect(mpv.writes.last, isEmpty);
    }
    mpv.telemetry = metrics(labels);
    expect(await apply(), isTrue);
    expect(mpv.writes.last, contains('CuNNy2-4x16-NVL'));
    expect(await apply(native: true), isFalse);
    expect(mpv.writes.last, isEmpty);
    mpv.telemetry = metrics(hybridRequiredPasses(nvlPreset, nativeSize: true));
    expect(await apply(native: true), isTrue);
    expect(mpv.writes.last, contains('Hybrid-RestoreS.glsl'));
    final trace = CunnyTraceEvidence(labels);
    for (final name in labels) {
      trace.record(
        prefix: 'libmpv_render',
        level: 70,
        line: "pass 'user shader: $name (main)': last 248us avg 248us",
      );
    }
    expect(trace.accepted, isTrue);
  });

  const nvlCases = [
    (CunnyPreset.ultraPerformance, 'veryfast', false),
    (CunnyPreset.performance, 'faster', false),
    (CunnyPreset.balanced, 'fast', false),
    (CunnyPreset.quality, '4x12', true),
    (CunnyPreset.ultraQuality, '4x16', true),
  ];
  for (final (nvlPreset, name, rgb) in nvlCases) {
    test(
      'NVL $name only loads its assets; FP32 retains weights, hook and dimensions',
      () async {
        final temp = await Directory.systemTemp.createTemp('cunny2-$name-');
        addTearDown(() => temp.delete(recursive: true));
        final bundle = _Bundle();
        final assets = CunnyModelAssets(
          bundle: bundle,
          cache: () async => temp,
        );
        final stem = 'CuNNy2-$name-NVL';
        expect(cunnyAssetStem(nvlPreset), stem);
        expect(
          cunny2ModelDisplayName(nvlPreset),
          'CuNNy2 ${name.replaceFirst('x', '×')} NVL',
        );
        final orig = File(await assets.shader(nvlPreset, legacyGl: false));
        final gl = File(await assets.shader(nvlPreset, legacyGl: true));
        final raw = await orig.readAsString(), fp32 = await gl.readAsString();
        expect(orig.path, endsWith('/$stem.glsl'));
        expect(gl.path, isNot(orig.path));
        expect(fp32, contains('#define M3x4 mat3x4'));
        expect(fp32, contains('#define V3 vec3'));
        expect(fp32, isNot(contains('#extension')));
        final coeff = RegExp(r'^\s*r\d+\s*\+=.*$', multiLine: true);
        expect(
          coeff.allMatches(fp32).map((m) => m[0]),
          coeff.allMatches(raw).map((m) => m[0]),
        );
        expect(
          RegExp(
            r'^//!DESC (.+)$',
            multiLine: true,
          ).allMatches(fp32).map((m) => m[1]),
          orderedEquals(cunny2UpstreamPasses(nvlPreset)),
        );
        expect(
          (rgb
                  ? RegExp(r'^//!HOOK MAIN$', multiLine: true)
                  : RegExp(r'^//!HOOK LUMA$', multiLine: true))
              .allMatches(fp32),
          hasLength(rgb ? 6 : 4),
        );
        expect(
          () => cunnyLegacyGlSource(raw.replaceFirst('f16mat3x4', 'unknown')),
          throwsA(isA<FormatException>()),
        );
        expect(
          bundle.reads.toSet(),
          equals({
            'assets/cunny/nvl/models.json',
            'assets/cunny/nvl/float/$stem.glsl',
          }),
        );
        final metal = File(await assets.metal(nvlPreset));
        expect(metal.path, endsWith('/$stem.cny'));
        expect(
          ascii.decode((await metal.readAsBytes()).sublist(0, 4)),
          rgb ? 'CNY3' : 'CNY1',
        );
      },
    );

    test(
      'NVL $name accepts all own measured passes and rejects a different preset',
      () async {
        final mpv = _Mpv();
        final backend = CunnyMpvBackend(
          hybridShader: mpv.hybridAsset,
          admissionWindow: const Duration(milliseconds: 3),
        );
        final other = nvlPreset == CunnyPreset.ultraQuality
            ? CunnyPreset.quality
            : CunnyPreset.ultraQuality;
        Future<bool> apply() => backend.apply(
          getProperty: mpv.get,
          setProperty: mpv.set,
          preset: nvlPreset,
          isCurrent: () => true,
        );
        mpv.telemetry = mpv.evidence(other);
        expect(await apply(), isFalse);
        expect(mpv.writes.last, isEmpty);
        mpv.telemetry = mpv.evidence(nvlPreset);
        expect(await apply(), isTrue);
        expect(mpv.writes.last, contains('CuNNy2-$name-NVL.glsl'));
      },
    );
  }

  test('materializer is lazy; float32 transform and digest checks use bundled coefficients', () async {
    final temp = await Directory.systemTemp.createTemp('cunny-asset-test-');
    addTearDown(() => temp.delete(recursive: true));
    final bundle = _Bundle();
    final a = CunnyModelAssets(bundle: bundle, cache: () async => temp);
    expect(bundle.reads, isEmpty);
    for (final p in CunnyPreset.values) {
      final orig = File(await a.shader(p, legacyGl: false));
      final gl = File(await a.shader(p, legacyGl: true));
      final raw = await orig.readAsString(), prepared = await gl.readAsString();
      expect(prepared, cunnyLegacyGlSource(raw));
      expect(prepared, contains('GNU Lesser General Public'));
      expect(prepared, isNot(contains('#extension')));
      final coeff = RegExp(r'^\s*r\d+\s*\+=.*$', multiLine: true);
      expect(
        coeff.allMatches(prepared).map((m) => m[0]),
        coeff.allMatches(raw).map((m) => m[0]),
      );
      await gl.writeAsString('corrupt');
      await a.shader(p, legacyGl: true);
      expect(await gl.readAsString(), prepared);
    }
    expect(bundle.reads.any((k) => k.contains('/metal/')), isFalse);
    bundle.corrupt = 'assets/cunny/nvl/float/${cunnyAssetStem(preset)}.glsl';
    await expectLater(a.shader(preset, legacyGl: true), throwsFormatException);
  });

  test('application asset bundle ships exactly five NVL shader/Metal model pairs and no standalone DS or SOFT', () async {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final modelAssets = manifest.listAssets().where(
      (path) =>
          path.startsWith('assets/cunny/') &&
          (path.endsWith('.glsl') || path.endsWith('.cny')),
    );
    final expected = <String>{
      for (final preset in CunnyPreset.values) ...{
        'assets/cunny/nvl/float/${cunnyAssetStem(preset)}.glsl',
        'assets/cunny/metal/${cunnyAssetStem(preset)}.cny',
      },
    };
    expect(modelAssets.toSet(), expected);
  });

  test('redistributable model and Restore notices remain readable offline', () async {
    // The feature no longer has a licenses button. The licenses themselves must
    // remain in the distributable asset bundle, not just in the source checkout.
    for (final (name, witness) in [
      ('NOTICE.txt', 'funnyplanter'),
      ('COPYING', 'GNU GENERAL PUBLIC LICENSE'),
      ('COPYING.LESSER', 'GNU LESSER GENERAL PUBLIC LICENSE'),
      ('Anime4K-Restore-MIT.txt', 'bloc97'),
    ]) {
      final body = await rootBundle.loadString('assets/cunny/licenses/$name');
      expect(body, contains(witness), reason: name);
    }
  });

  test(
    'metal sidecar and model are integrity checked, adjacent and selected only',
    () async {
      final temp = await Directory.systemTemp.createTemp('cunny-metal-files-');
      addTearDown(() => temp.delete(recursive: true));
      final bundle = _Bundle();
      final file = File(
        await CunnyModelAssets(
          bundle: bundle,
          cache: () async => temp,
        ).metal(preset),
      );
      expect(File('${file.parent.path}/goldens.json').existsSync(), isTrue);
      expect(bundle.reads.where((k) => k.endsWith('.cny')), hasLength(1));
      expect(bundle.reads.where((k) => k.endsWith('.glsl')), isEmpty);
    },
  );
}
