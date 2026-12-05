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
  final selected = <({bool ds, bool nativeSize})>[];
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
    required bool ds,
    required bool nativeSize,
  }) async {
    selected.add((ds: ds, nativeSize: nativeSize));
    legacy = legacyGl;
    loads++;
    return '/tmp/${nativeSize ? 'native' : 'upscale'}/${cunnyModelStem(p, ds: ds)}.glsl';
  }

  String evidence(
    CunnyPreset p, {
    int last = 34,
    bool ds = false,
    bool nativeSize = false,
  }) => jsonEncode({
    'fresh': [
      for (final n in cunnyRequiredPasses(p, ds: ds, nativeSize: nativeSize))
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
        ds: ds,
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
      expect(m.selected.last, (ds: true, nativeSize: true));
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
      expect(cunnyRequiredPasses(p, ds: true), {
        ...labels,
        '$stem-out-shuffle',
      });
      expect(cunnyRequiredPasses(p, ds: true, nativeSize: true), {
        ...labels,
        '$stem-out-native',
      });
      expect(cunnyRequiredPasses(p, nativeSize: true), isEmpty);
      expect(cunnyRequiredPasses(p).intersection(labels), isEmpty);
    }
  });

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
      shader: (p, {required legacyGl, required ds, required nativeSize}) async {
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
