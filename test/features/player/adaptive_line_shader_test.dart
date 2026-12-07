import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/features/player/data/adaptive_line_assets.dart';
import 'package:animewitcher/features/player/data/adaptive_line_source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Off has no I/O, source, chain hash change or dispatch', () async {
    expect(await adaptiveLinePath(AdaptiveLines.off), isNull);
    expect(adaptiveLineShader(AdaptiveLines.off), isEmpty);
    expect(adaptivePipelineIdentity('old', AdaptiveLines.off), 'old');
    expect(classicLinePaths('missing', [], null), isEmpty);
  });

  test('exactly one optional source-size pass, after original Clamp stats', () {
    const clamp = 'Anime4K_Clamp_Highlights.glsl';
    expect(classicLinePaths('', [], 'line'), ['line']);
    expect(
      insertAdaptiveLine(
        ['/a/c', '/a/r', '/tmp/lanczos-x2'],
        [clamp, 'r', 'x2'],
        'line',
      ),
      ['/a/c', 'line', '/a/r', '/tmp/lanczos-x2'],
    );
    expect(classicLinePaths('a', ['restore'], 'line'), ['line', 'a/restore']);
    for (final level in AdaptiveLines.values.skip(1)) {
      final code = adaptiveLineShader(level);
      expect('//!HOOK MAIN'.allMatches(code).length, 1);
      expect(code, isNot(contains('//!WIDTH')));
      expect(code, isNot(contains('//!SAVE')));
    }
  });

  test('GLSL and fused Metal share scalar model; golden is from the production shader', () {
    String tokens(String s) => s.replaceAll(RegExp(r'\s+'), '');
    final metal = File('native/anime4k_metal/CuNNyMetalHybrid.swift')
        .readAsStringSync();
    expect(tokens(metal), contains(tokens(adaptiveLineMath)));
    final fixture = jsonDecode(
      File('native/anime4k_metal/Anime4KMetalAdaptiveLinesFixture.json')
          .readAsStringSync(),
    );
    final original = base64Decode(fixture['inputRGB'] as String);
    final levels = <int>[];
    for (final level in AdaptiveLines.values.skip(1)) {
      final name = 'Adaptive-${level.index}.glsl';
      expect(fixture['inlineShaders'][name], adaptiveLineShader(level));
      final result = base64Decode(
        fixture['cases'][level.index - 1]['expectedRGB'] as String,
      );
      for (final (x, y) in [
        (4, 4),
        (1, 4),
        (9, 4),
        (3, 13),
        (18, 3),
        (16, 12),
        (17, 12),
      ]) {
        final i = 3 * (24 * y + x);
        expect(result.sublist(i, i + 3), original.sublist(i, i + 3));
      }
      levels.add(result[3 * (24 * 4 + 3)]);
    }
    expect(levels, [149, 145, 142, 138]);
  });
}
