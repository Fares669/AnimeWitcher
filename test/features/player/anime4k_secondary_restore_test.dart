import 'dart:io';
import 'dart:convert';

import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/data/anime4k_secondary_restore.dart';
import 'package:animewitcher/features/player/data/anime4k_shader_library.dart';
import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  const ordinary = 'Anime4K_Restore_CNN_S.glsl';
  const soft = 'Anime4K_Restore_CNN_Soft_S.glsl';
  const allLateVariants = [
    ordinary,
    soft,
    'Anime4K_Restore_CNN_M.glsl',
    'Anime4K_Restore_CNN_Soft_M.glsl',
    'Anime4K_Restore_CNN_L.glsl',
    'Anime4K_Restore_CNN_Soft_L.glsl',
  ];
  final zip = ZipDecoder().decodeBytes(
    File('assets/anime4k-preview/Anime4K_v4.0.zip').readAsBytesSync(),
  );
  List<int> bytes(String name) =>
      zip.files.singleWhere((f) => p.basename(f.name) == name).readBytes()!;

  test('threshold admits exactly 2× and requires an actual first upscale', () {
    bool admitted(int ow, int oh, int mw, int mh) =>
        _rpn(anime4kSecondaryRestoreWhen, {
          'NATIVE.w': 720,
          'NATIVE.h': 405,
          'OUTPUT.w': ow,
          'OUTPUT.h': oh,
          'MAIN.w': mw,
          'MAIN.h': mh,
        }) >
        0;
    expect(admitted(720, 405, 720, 405), isFalse);
    expect(admitted(864, 486, 1440, 810), isFalse);
    expect(admitted(1080, 608, 1440, 810), isFalse);
    expect(admitted(1440, 809, 1440, 810), isFalse);
    expect(admitted(1439, 810, 1440, 810), isFalse);
    expect(admitted(1440, 810, 1440, 810), isTrue);
    expect(admitted(1920, 1080, 1440, 810), isTrue);
    expect(admitted(1440, 810, 720, 405), isFalse);
    expect(admitted(1440, 810, 1440, 405), isFalse);
    expect(admitted(0, 0, 1440, 810), isFalse);
    expect(anime4kSecondaryRestoreWhen.split(' ').length, lessThan(32));
  });

  test('matches six pinned shaders; original code and bind limit unchanged', () {
    for (final name in allLateVariants) {
      final original = utf8.decode(bytes(name));
      final guarded = guardAnime4kSecondaryRestore(name, bytes(name))!;
      final gate = '//!WHEN $anime4kSecondaryRestoreWhen';
      expect(
        gate.allMatches(guarded).length,
        '//!DESC'.allMatches(original).length,
      );
      expect('//!BIND NATIVE'.allMatches(guarded), hasLength(1));
      expect(
        guarded.replaceAll('//!BIND NATIVE\n', '').replaceAll('$gate\n', ''),
        original,
      );
      int maxBindings(String text) =>
          text.split('//!DESC').fold(0, (max, pass) {
            final inputs = '//!BIND'.allMatches(pass).length;
            return inputs > max ? inputs : max;
          });
      expect(maxBindings(guarded), maxBindings(original));
      // A user could place a custom shader under an upstream-looking filename.
      expect(guardAnime4kSecondaryRestore(name, [...bytes(name), 42]), isNull);
    }
    expect(
      guardAnime4kSecondaryRestore('unrelated.glsl', bytes(ordinary)),
      isNull,
    );
  });

  test('identifies only the selected second Restore in the chain', () {
    String? secondary(
      Anime4kMode mode,
      Anime4kQuality quality, {
      List<String>? files,
    }) => resolveAnime4kChain(
      mode: mode,
      quality: quality,
      available: files ?? zip.files.map((f) => p.basename(f.name)),
    ).secondaryRestore;
    expect(secondary(Anime4kMode.aa, Anime4kQuality.s), isNull);
    expect(secondary(Anime4kMode.bb, Anime4kQuality.s), isNull);
    expect(secondary(Anime4kMode.a, Anime4kQuality.m), isNull);
    expect(secondary(Anime4kMode.b, Anime4kQuality.m), isNull);
    expect(secondary(Anime4kMode.ca, Anime4kQuality.m), isNull);
    expect(secondary(Anime4kMode.aa, Anime4kQuality.m), ordinary);
    expect(secondary(Anime4kMode.bb, Anime4kQuality.m), soft);
    expect(secondary(Anime4kMode.aa, Anime4kQuality.vl), allLateVariants[2]);
    expect(secondary(Anime4kMode.bb, Anime4kQuality.ul), allLateVariants[5]);
    expect(
      secondary(Anime4kMode.aa, Anime4kQuality.m, files: [ordinary]),
      isNull,
    );
  });

  test('uses the same derived shader for Metal, mpv and its pipeline identity', () async {
    final directory = await Directory.systemTemp.createTemp('aw-restore-src');
    final cache = await Directory.systemTemp.createTemp('aw-restore-cache');
    addTearDown(() async {
      await directory.delete(recursive: true);
      await cache.delete(recursive: true);
    });
    for (final file in zip.files.where((f) => f.isFile)) {
      final name = p.basename(file.name);
      await File(p.join(directory.path, name)).writeAsBytes(bytes(name));
    }
    final library = Anime4kShaderLibrary(secondaryRestoreCache: cache);
    Future<Anime4kPipeline> resolve(Anime4kMode mode) => library.pipeline(
      mode: mode,
      quality: Anime4kQuality.m,
      directory: directory.path,
    );
    final first = await resolve(Anime4kMode.a);
    final guarded = await resolve(Anime4kMode.aa);
    final path = guarded.sourcePaths.singleWhere(
      (f) => p.basename(f) == ordinary,
    );
    expect(p.isWithin(cache.path, path), isTrue);
    expect(first.sourcePaths, isNot(contains(path)));
    final derived = await File(path).readAsBytes();
    expect(guarded.pipelineHash, endsWith(sha256.convert(derived).toString()));
    expect(
      await File(p.join(directory.path, ordinary)).readAsBytes(),
      bytes(ordinary),
    );
    final mpv = await guarded.pathsForMpv(materialize: (s) async => s);
    expect(mpv.singleWhere((f) => p.basename(f) == ordinary), path);
    expect((await resolve(Anime4kMode.aa)).sourcePaths, guarded.sourcePaths);

    // Changed custom content must not get rewritten with upstream assumptions.
    final uploaded = File(p.join(directory.path, ordinary));
    await uploaded.writeAsString('// user supplied', mode: FileMode.append);
    final custom = await resolve(Anime4kMode.aa);
    expect(custom.sourcePaths, contains(uploaded.path));
    expect(custom.pipelineHash, isNot(contains('/secondary-restore/')));
    expect(custom.pipelineHash, isNot(guarded.pipelineHash));
  });

  test(
    'inaccessible derivation cache leaves the original shader intact',
    () async {
      final source = await File(
        p.join(
          Directory.systemTemp.path,
          'aw-pinned-source-${DateTime.now().microsecondsSinceEpoch}',
        ),
      ).writeAsBytes(bytes(ordinary));
      addTearDown(() => source.delete());
      expect(
        await materializeAnime4kSecondaryRestore(
          sourcePath: source.path,
          name: ordinary,
          sourceDigest: sha256.convert(bytes(ordinary)).toString(),
          cacheRoot: Directory(source.path),
        ),
        isNull,
      );
    },
  );
}

// Independent evaluator using the intersection of operators supported by both
// pinned pipelines. Runtime execution is also tested with real renderer passes.
num _rpn(String expression, Map<String, int> sizes) {
  final values = <num>[];
  for (final token in expression.split(' ')) {
    if (sizes[token] case final size?) {
      values.add(size);
    } else if (int.tryParse(token) case final n?) {
      values.add(n);
    } else {
      final b = values.removeLast(), a = values.removeLast();
      values.add(switch (token) {
        '*' => a * b,
        '-' => a - b,
        '>' => a > b ? 1 : 0,
        '<' => a < b ? 1 : 0,
        _ => throw ArgumentError.value(token),
      });
    }
  }
  return values.single;
}
