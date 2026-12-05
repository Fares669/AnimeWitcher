import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/features/player/data/cunny_model_assets.dart';
import 'package:animewitcher/features/player/data/cunny_model_profiles.dart';
import 'package:animewitcher/features/player/data/cunny_mpv_backend.dart';
import 'package:animewitcher/features/player/data/cunny_pass_evidence.dart';
import 'package:animewitcher/features/player/data/upscaling_preferences.dart';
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
  final selected = <({bool ds, bool nativeSize, CunnyDsSharpness sharpness})>[];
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

  Future<String> asset(
    CunnyPreset p, {
    required bool legacyGl,
    required CunnyFamily family,
    required bool nativeSize,
    required CunnyDsSharpness sharpness,
  }) async {
    final ds = family == CunnyFamily.ds;
    selected.add((ds: ds, nativeSize: nativeSize, sharpness: sharpness));
    legacy = legacyGl;
    loads++;
    return '/tmp/${nativeSize ? 'native' : 'upscale'}/${cunnyAssetStem(family, p)}.glsl';
  }

  String evidence(
    CunnyPreset p, {
    int last = 34,
    CunnyFamily? family,
    bool ds = false,
    bool nativeSize = false,
    CunnyDsSharpness sharpness = CunnyDsSharpness.original,
  }) => jsonEncode({
    'fresh': [
      for (final n in cunnyRequiredPasses(
        p,
        family: family ?? (ds ? CunnyFamily.ds : CunnyFamily.soft),
        nativeSize: nativeSize,
        sharpness: sharpness,
      ))
        {'desc': 'user shader: $n (luma)', 'last': last, 'count': 4},
    ],
    'redraw': <Object>[],
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const preset = CunnyPreset.performance;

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
      final b = CunnyMpvBackend(shader: m.asset);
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
      shader: m.asset,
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
    expect(m.writes, [contains('SOFT.glsl'), '']);
  });

  test(
    'accepted pass set -> active; clear removes only owned shader property',
    () async {
      final m = _Mpv();
      m.telemetry = m.evidence(preset);
      final b = CunnyMpvBackend(shader: m.asset);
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

  test(
    'source-size DS requires the selected DS model and native output stage',
    () async {
      final m = _Mpv(),
          b = CunnyMpvBackend(
            shader: m.asset,
            admissionWindow: const Duration(milliseconds: 5),
          );
      Future<bool> apply({bool nativeSize = true, bool ds = true}) => b.apply(
        getProperty: m.get,
        setProperty: m.set,
        preset: preset,
        family: ds ? CunnyFamily.ds : CunnyFamily.soft,
        nativeSize: nativeSize,
        isCurrent: () => true,
      );
      // An echoed shader path or stale SOFT/2x-DS/wrong-model telemetry
      // must not label a native-size frame as enhanced.
      for (final stale in [
        m.evidence(preset),
        m.evidence(preset, ds: true),
        m.evidence(CunnyPreset.quality, ds: true, nativeSize: true),
      ]) {
        m.telemetry = stale;
        expect(await apply(), isFalse);
        expect(m.writes.last, '');
      }
      m.telemetry = m.evidence(preset, ds: true, nativeSize: true);
      expect(await apply(), isTrue);
      expect(m.selected.last, (
        ds: true,
        nativeSize: true,
        sharpness: CunnyDsSharpness.original,
      ));
      expect(m.writes.last, contains('native/CuNNy-fast-DS.glsl'));
      expect(await apply(nativeSize: false), isFalse);
      m.telemetry = m.evidence(preset, ds: true);
      expect(await apply(nativeSize: false), isTrue);
      expect(m.writes.last, contains('upscale/CuNNy-fast-DS.glsl'));
      final count = m.writes.length, loads = m.loads;
      expect(await apply(ds: false), isFalse);
      expect(m.writes.length, count);
      expect(m.loads, loads);
    },
  );

  test('each DS preset has disjoint 2x / native and SOFT proof labels', () {
    const models = ['faster', 'fast', '2x12', '4x12', '4x16'];
    for (final (i, p) in CunnyPreset.values.indexed) {
      final stem = 'CuNNy-${models[i]}-DS';
      final labels = {
        '$stem-in',
        for (var k = 1; k <= (i < 3 ? 2 : 4); k++) '$stem-conv$k',
      };
      expect(cunnyRequiredPasses(p, family: CunnyFamily.ds), {
        ...labels,
        '$stem-out-shuffle',
      });
      expect(cunnyRequiredPasses(p, family: CunnyFamily.ds, nativeSize: true), {
        ...labels,
        '$stem-out-native',
      });
      expect(cunnyRequiredPasses(p, nativeSize: true), isEmpty);
      expect(cunnyRequiredPasses(p).intersection(labels), isEmpty);
    }
  });

  test(
    'DS sharpness needs matching profile, output route and timed strength',
    () async {
      const light = CunnyDsSharpness.light;
      const medium = CunnyDsSharpness.medium;
      const original = CunnyDsSharpness.original;
      final m = _Mpv();
      final backend = CunnyMpvBackend(
        shader: m.asset,
        admissionWindow: const Duration(milliseconds: 5),
      );
      Future<bool> apply(
        CunnyDsSharpness s, {
        bool ds = true,
        bool nativeSize = true,
      }) => backend.apply(
        getProperty: m.get,
        setProperty: m.set,
        preset: preset,
        isCurrent: () => true,
        family: ds ? CunnyFamily.ds : CunnyFamily.soft,
        nativeSize: nativeSize,
        sharpness: s,
      );
      String proof(CunnyDsSharpness s, {bool nativeSize = true}) =>
          m.evidence(preset, ds: true, nativeSize: nativeSize, sharpness: s);

      for (final stale in [
        proof(original),
        proof(medium),
        proof(light, nativeSize: false),
        proof(light).replaceFirst('-sharp-native-light', '-unrelated'),
      ]) {
        m.telemetry = stale;
        expect(await apply(light), isFalse);
        expect(m.writes.last, '');
      }
      m.telemetry = proof(light);
      expect(await apply(light), isTrue);
      expect(m.selected.last, (ds: true, nativeSize: true, sharpness: light));
      expect(await apply(original), isFalse);
      expect(m.writes.last, '');

      m.telemetry = proof(medium, nativeSize: false);
      expect(await apply(medium, nativeSize: false), isTrue);
      expect(m.selected.last, (ds: true, nativeSize: false, sharpness: medium));
      m.telemetry = m.evidence(preset);
      expect(await apply(medium, ds: false, nativeSize: false), isTrue);
      expect(m.selected.last, (
        ds: false,
        nativeSize: false,
        sharpness: original,
      ));
    },
  );

  test('wrong path readback disqualifies even when renderer reports old same-model telemetry', () async {
    final m = _Mpv()..accept = false;
    m.telemetry = m.evidence(preset);
    final b = CunnyMpvBackend(shader: m.asset);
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
      shader:
          (
            p, {
            required legacyGl,
            required family,
            required nativeSize,
            required sharpness,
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
    final labels = cunnyRequiredPasses(preset);
    expect(cunnyTimedPasses(m.evidence(preset), labels), isTrue);
    for (final value in [
      'registered CuNNy',
      '[]',
      '{}',
      m.evidence(preset, last: 0),
      m.evidence(CunnyPreset.balanced),
      m.evidence(preset).replaceAll('-conv1', '-conv10'),
      m.evidence(preset).replaceFirst('"fresh":', '"other":'),
    ]) {
      expect(cunnyTimedPasses(value, labels), isFalse);
    }
  });

  test('legacy mpv compilation failure still lists passes but cannot pass admission', () {
    final labels = cunnyRequiredPasses(preset);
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

  test('NVL admits only the six measured RGB passes, never old luma or malformed stages', () async {
    const nvl = CunnyFamily.nvl;
    const nvlPreset = CunnyPreset.ultraQuality;
    final labels = cunnyRequiredPasses(nvlPreset, family: nvl);
    expect(labels, hasLength(6));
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
      shader: mpv.asset,
      admissionWindow: const Duration(milliseconds: 5),
    );
    Future<bool> apply({bool native = false}) => backend.apply(
      getProperty: mpv.get,
      setProperty: mpv.set,
      preset: nvlPreset,
      family: nvl,
      nativeSize: native,
      isCurrent: () => true,
    );
    for (final bad in [
      mpv.evidence(nvlPreset),
      metrics(cunnyRequiredPasses(CunnyPreset.quality, family: nvl)),
      metrics(cunnyRequiredPasses(CunnyPreset.balanced, family: nvl)),
      metrics(labels.skip(1)),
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
    final count = mpv.writes.length;
    expect(await apply(native: true), isFalse);
    expect(mpv.writes.length, count);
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
        const family = CunnyFamily.nvl;
        final stem = 'CuNNy2-$name-NVL';
        expect(cunnyAssetStem(family, nvlPreset), stem);
        expect(
          cunny2ModelDisplayName(nvlPreset),
          'CuNNy2 ${name.replaceFirst('x', '×')} NVL',
        );
        final orig = File(
          await assets.shader(nvlPreset, legacyGl: false, family: family),
        );
        final gl = File(
          await assets.shader(nvlPreset, legacyGl: true, family: family),
        );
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
          orderedEquals(cunnyRequiredPasses(nvlPreset, family: family)),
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
            'assets/cunny/models.json',
            'assets/cunny/nvl/float/$stem.glsl',
          }),
        );
        final noDsSharpness = await assets.shader(
          nvlPreset,
          legacyGl: true,
          family: family,
          sharpness: CunnyDsSharpness.veryStrong,
        );
        expect(noDsSharpness, gl.path);
        expect(
          () => assets.shader(
            nvlPreset,
            legacyGl: false,
            family: family,
            nativeSize: true,
          ),
          throwsArgumentError,
        );
        final metal = File(await assets.metal(nvlPreset, family: family));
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
        const nvl = CunnyFamily.nvl;
        final mpv = _Mpv();
        final backend = CunnyMpvBackend(
          shader: mpv.asset,
          admissionWindow: const Duration(milliseconds: 3),
        );
        final other = nvlPreset == CunnyPreset.ultraQuality
            ? CunnyPreset.quality
            : CunnyPreset.ultraQuality;
        Future<bool> apply() => backend.apply(
          getProperty: mpv.get,
          setProperty: mpv.set,
          preset: nvlPreset,
          family: nvl,
          isCurrent: () => true,
        );
        mpv.telemetry = mpv.evidence(other, family: nvl);
        expect(await apply(), isFalse);
        expect(mpv.writes.last, isEmpty);
        mpv.telemetry = mpv.evidence(nvlPreset, family: nvl);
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
    bundle.corrupt = 'assets/cunny/soft/float/${cunnyModelStem(preset)}.glsl';
    await expectLater(a.shader(preset, legacyGl: true), throwsFormatException);
  });

  test(
    'DS sharpening preserves pinned weights, precision and default cache files',
    () async {
      final temp = await Directory.systemTemp.createTemp('cunny-ds-sharp-');
      addTearDown(() => temp.delete(recursive: true));
      final a = CunnyModelAssets(bundle: _Bundle(), cache: () async => temp);
      final coefficients = RegExp(r'^\s*r\d+\s*\+=.*$', multiLine: true);
      final descriptions = RegExp(r'^//!DESC (\S+)$', multiLine: true);
      final paths = <String>{};
      for (final p in CunnyPreset.values) {
        final shipped = await File(
          'assets/cunny/ds/float/${cunnyModelStem(p, ds: true)}.glsl',
        ).readAsString();
        for (final nativeSize in [false, true]) {
          final unfiltered = nativeSize
              ? cunnyNativeSizeDsSource(shipped)
              : shipped;
          for (final legacyGl in [false, true]) {
            final expected = legacyGl
                ? cunnyLegacyGlSource(unfiltered)
                : unfiltered;
            for (final sharpness in CunnyDsSharpness.values) {
              final file = File(
                await a.shader(
                  p,
                  family: CunnyFamily.ds,
                  nativeSize: nativeSize,
                  legacyGl: legacyGl,
                  sharpness: sharpness,
                ),
              );
              expect(paths.add(file.path), isTrue);
              final source = await file.readAsString();
              if (sharpness == CunnyDsSharpness.original) {
                expect(source, expected);
                expect(file.path, isNot(contains('ds-sharp-v1-')));
              } else {
                expect(source, contains('//!SAVE CUNNY_DS_RECON\n'));
                expect(
                  source,
                  contains('float correction = ${sharpness.amount} * '),
                );
                expect(
                  source,
                  contains(
                    '-${sharpness.maxCorrection}, ${sharpness.maxCorrection}',
                  ),
                );
                expect(file.path, contains('ds-sharp-v1-${sharpness.name}'));
                expect(
                  RegExp(r'^//!WHEN ', multiLine: true).allMatches(source),
                  hasLength(
                    nativeSize ? 0 : descriptions.allMatches(source).length,
                  ),
                );
              }
              expect(source.contains('#extension'), !legacyGl);
              expect(
                coefficients.allMatches(source).map((m) => m[0]),
                coefficients.allMatches(expected).map((m) => m[0]),
              );
              expect(
                descriptions.allMatches(source).map((m) => m[1]),
                orderedEquals(
                  cunnyRequiredPasses(
                    p,
                    family: CunnyFamily.ds,
                    nativeSize: nativeSize,
                    sharpness: sharpness,
                  ),
                ),
              );
            }
          }
        }
      }
      final soft = await a.shader(preset, legacyGl: true);
      expect(
        await a.shader(
          preset,
          legacyGl: true,
          sharpness: CunnyDsSharpness.medium,
        ),
        soft,
      );
      expect(
        () => cunnySharpenedDsSource(
          File(soft).readAsStringSync(),
          nativeSize: false,
          sharpness: CunnyDsSharpness.medium,
        ),
        throwsFormatException,
      );
    },
  );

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
