import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/features/player/data/adaptive_line_source.dart';
import 'package:animewitcher/features/player/data/anime4k_mpv_audit.dart';
import 'package:animewitcher/features/player/data/mpv_pass_evidence.dart';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a known final Restore label matches every shipped family and size', () {
    final archive = ZipDecoder().decodeBytes(
      File('assets/anime4k-preview/Anime4K_v4.0.zip').readAsBytesSync(),
    );
    final files = archive.files.where(
      (e) => e.isFile && e.name.startsWith('Anime4K_Restore_CNN_'),
    );
    expect(files.length, 10);
    final labels = RegExp(r'^//!DESC ([^\r\n]+)', multiLine: true);
    for (final entry in files) {
      final last = labels.allMatches(utf8.decode(entry.content)).last.group(1);
      expect(classicMpvAuditPass([entry.name]), last, reason: entry.name);
    }
  });

  test('conditional neural scaling and Clamp are not required proof', () {
    const whenOnly = [
      'Anime4K_Clamp_Highlights.glsl',
      'Anime4K_Upscale_Denoise_CNN_x2_S.glsl',
      'Anime4K_Upscale_CNN_x2_S.glsl',
    ];
    expect(classicMpvAuditPass(whenOnly), isNull);
    expect(
      classicMpvAuditPass(whenOnly, withAdaptive: true),
      adaptiveLinePassName,
    );
  });

  test('declare a pass observed only for an exact, real, timed render', () {
    const name = 'Anime4K-v4.0-Restore-CNN-(S)-Conv-3x3x3x8';
    final evidence = MpvPassEvidence.forClassicShader(name);
    void record(
      String line, {
      String prefix = 'libmpv_render',
      int level = 70,
    }) {
      evidence.record(prefix: prefix, level: level, line: line);
    }

    record('Registering hook: $name');
    record("pass 'user shader: $name (rgb)': last 0us avg 0us peak 0us");
    record(
      "pass 'user shader: $name (rgb) COPY': last 20us avg 20us peak 20us",
    );
    record(
      "pass 'user shader: $name (rgb)': last 20us avg 20us peak 20us",
      prefix: 'other',
    );
    expect(evidence.accepted, isFalse);
    record(
      "pass 'user shader: $name (rgb)': last 20us avg 20us peak 20us",
      prefix: 'vo/gpu/opengl',
    );
    expect(evidence.accepted, isTrue);
    record('Shader compile failed', level: 20);
    expect(evidence.accepted, isFalse);
  });
}
