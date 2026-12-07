import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/data/adaptive_line_source.dart';
import 'package:animewitcher/features/player/data/anime4k_download.dart';
import 'package:animewitcher/features/player/data/anime4k_shader_library.dart';
import 'package:animewitcher/features/player/data/hybrid_mpv_shader.dart';
import 'package:animewitcher/features/player/data/preview_lanczos.dart';
import 'package:animewitcher/features/player/data/upscaling_preview_mpv.dart';
import 'package:animewitcher/features/player/data/upscaling_preferences.dart';
import 'package:animewitcher/features/player/data/upscaling_preview_renderer.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory scratch;
  late Directory models;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('preview-renderer-test-');
    scratch = await Directory(p.join(root.path, 'scratch')).create();
    models = await Directory(p.join(root.path, 'models')).create();
  });
  tearDown(() async => root.delete(recursive: true));

  Future<String> makeAnime4kShaders(String subdirectory) async {
    final directory = await Directory(p.join(root.path, subdirectory)).create();
    for (final name in [
      'Anime4K_Clamp_Highlights.glsl',
      'Anime4K_Restore_CNN_M.glsl',
      'Anime4K_Upscale_CNN_x2_M.glsl',
      'Anime4K_Upscale_CNN_x2_S.glsl',
    ]) {
      await File(p.join(directory.path, name)).writeAsString('// test shader');
    }
    return directory.path;
  }

  test('upscaler Off + a line level previews only one 1× shader; no network assets', () async {
    final bundle = _AssetProbe();
    final source = _image(45, 37);
    for (final apple in [false, true]) {
      var calls = 0;
      final r = DefaultUpscalingPreviewRenderer(
        useAppleMetal: apple,
        tempRoot: scratch,
        mpvLibrary: () => 'fake-mpv',
        bundledAnime4kDirectory: () async => throw StateError('loaded upstream CNN for standalone'),
        hybridAssets: HybridShaderAssets(bundle: bundle, cache: () async => models),
        anime4kMetalRenderer: (input, output, paths, hash, width, height) async {
          calls++;
          expect(paths.length, 1);
          expect(await File(paths.single).readAsString(), adaptiveLineShader(AdaptiveLines.medium));
          expect((width,height), (null,null));
          await File(output).writeAsBytes(_image(45,37,offset:7));
          return true;
        },
        mpvRenderer: ({required libraryPath, required inputPath, required shaderChain,
          required width, required height, required requiredPasses}) async {
          calls++;
          expect(requiredPasses, {adaptiveLinePassName});
          expect(await File(shaderChain).readAsString(), adaptiveLineShader(AdaptiveLines.medium));
          expect((width,height), (45,37));
          return _image(width,height,offset:7);
        },
      );
      final result = await r.render(UpscalingPreviewRequest(
        engine: UpscalingEngine.off, sourceImageBytes: source, adaptiveLines: AdaptiveLines.medium,
      ));
      expect(result.unavailableReason, isNull);
      expect((result.width,result.height), (45,37));
      expect(bundle.reads, isEmpty);
      expect(calls, 1);
    }
  }, skip: !Platform.isLinux);

  test(
    'invalid input or unsupported driver never starts a preview job',
    () async {
      var calls = 0;
      final renderer = DefaultUpscalingPreviewRenderer(
        tempRoot: scratch,
        mpvLibrary: () => 'fake-mpv',
        mpvRenderer:
            ({
              required libraryPath,
              required inputPath,
              required shaderChain,
              required width,
              required height,
              required requiredPasses,
            }) async {
              calls++;
              return null;
            },
      );
      final malformed = await renderer.render(
        UpscalingPreviewRequest(
          engine: UpscalingEngine.hybrid,
          sourceImageBytes: Uint8List.fromList([0, 1, 2, 3]),
        ),
      );
      final impossible = await renderer.render(
        UpscalingPreviewRequest(
          engine: UpscalingEngine.off,
          sourceImageBytes: _image(32, 24),
        ),
      );
      final unsupported =
          await DefaultUpscalingPreviewRenderer(
            tempRoot: scratch,
            mpvLibrary: () => throw StateError('unavailable'),
          ).render(
            UpscalingPreviewRequest(
              engine: UpscalingEngine.hybrid,
              sourceImageBytes: _image(32, 24),
            ),
          );
      expect(
        malformed.unavailableReason,
        UpscalingPreviewUnavailable.invalidInput,
      );
      expect(
        impossible.unavailableReason,
        UpscalingPreviewUnavailable.invalidInput,
      );
      expect(
        unsupported.unavailableReason,
        UpscalingPreviewUnavailable.unsupported,
      );
      expect(calls, 0);
      expect(scratch.listSync(), isEmpty);
    },
    skip: !Platform.isLinux,
  );

  test('native-size Hybrid fits the held frame without resizing its aspect or reading NVL', () async {
    late String input;
    final renderer = DefaultUpscalingPreviewRenderer(
      hybridAssets: HybridShaderAssets(cache: () async => models),
      tempRoot: scratch,
      mpvLibrary: () => 'fake-mpv',
      mpvRenderer:
          ({
            required libraryPath,
            required inputPath,
            required shaderChain,
            required width,
            required height,
            required requiredPasses,
          }) async {
            input = inputPath;
            expect(libraryPath, 'fake-mpv');
            expect((width, height), (256, 128));
            final bytes = await File(inputPath).readAsBytes();
            const header =
                'YUV4MPEG2 W256 H128 F24:1 Ip A1:1 C444 XCOLORRANGE=FULL\n';
            expect(ascii.decode(bytes.sublist(0, header.length)), header);
            const frameLength = 6 + 256 * 128 * 3;
            expect(bytes.length, header.length + 5 * frameLength);
            final first = bytes.sublist(
              header.length,
              header.length + frameLength,
            );
            expect(ascii.decode(first.sublist(0, 6)), 'FRAME\n');
            // Warm-up never changes the chosen still.
            for (var n = 1; n < 5; n++) {
              final start = header.length + n * frameLength;
              expect(bytes.sublist(start, start + frameLength), first);
            }
            final source = await File(shaderChain).readAsString();
            expect(requiredPasses, {
              for (var i = 1; i <= 4; i++) 'AWHybrid-RestoreS-$i-Only',
            });
            expect(source, contains('AWHybrid-RestoreS-4-Only'));
            expect(source, isNot(contains('//!COMPUTE')));
            return _image(width, height, offset: 7);
          },
    );
    final result = await renderer.render(
      UpscalingPreviewRequest(
        engine: UpscalingEngine.hybrid,
        sourceImageBytes: _image(640, 320),
        nativeSize: true,
        cunnyPreset: CunnyPreset.performance,
      ),
    );
    expect(result.unavailableReason, isNull);
    expect((result.width, result.height), (256, 128));
    expect(await File(input).exists(), isFalse);
    expect(scratch.listSync(), isEmpty);
  }, skip: !Platform.isLinux);

  test('Hybrid 1× never reads NVL; 2× proves Restore then the chosen NVL on the same input', () async {
    final bundle = _AssetProbe();
    final hybrid = HybridShaderAssets(
      bundle: bundle,
      cache: () async => models,
    );
    final original = _image(45, 37);
    final calls =
        <({int width, int height, String glsl, Set<String> passes})>[];
    final renderer = DefaultUpscalingPreviewRenderer(
      tempRoot: scratch,
      hybridAssets: hybrid,
      mpvLibrary: () => 'fake-mpv',
      mpvRenderer:
          ({
            required libraryPath,
            required inputPath,
            required shaderChain,
            required width,
            required height,
            required requiredPasses,
          }) async {
            calls.add((
              width: width,
              height: height,
              glsl: await File(shaderChain).readAsString(),
              passes: requiredPasses,
            ));
            return _image(width, height, offset: 7);
          },
    );
    Future<UpscalingPreviewResult> run(bool native, CunnyPreset preset) =>
        renderer.render(
          UpscalingPreviewRequest(
            engine: UpscalingEngine.hybrid,
            nativeSize: native,
            cunnyPreset: preset,
            sourceImageBytes: original,
          ),
        );
    final source = await run(true, CunnyPreset.ultraQuality);
    expect(source.unavailableReason, isNull);
    expect(bundle.reads, [hybridRestoreAsset]); // Not even an NVL manifest.
    final first = calls.single;
    expect((first.width, first.height), (45, 37));
    expect(first.passes, {
      for (final i in [1, 2, 3, 4]) 'AWHybrid-RestoreS-$i-Only',
    });
    expect(first.glsl, isNot(contains('//!COMPUTE')));
    expect(source.originalPng, original);
    for (final (tier, stem) in [
      (CunnyPreset.performance, 'faster'),
      (CunnyPreset.ultraQuality, '4x16'),
    ]) {
      bundle.reads.clear();
      final scaled = await run(false, tier);
      expect(scaled.unavailableReason, isNull);
      final expectedNvl = 'CuNNy-$stem-NVL';
      expect(bundle.reads.where((e) => e.contains('/float/')), hasLength(1));
      expect(
        bundle.reads.singleWhere((e) => e.contains('/float/')),
        contains('$stem-NVL.glsl'),
      );
      final last = calls.last;
      expect((last.width, last.height), (90, 74));
      expect(
        last.passes,
        containsAll([for (var i = 1; i <= 4; i++) 'AWHybrid-RestoreS-$i']),
      );
      expect(
        last.passes.where((e) => e.startsWith(expectedNvl)),
        hasLength(tier == CunnyPreset.performance ? 4 : 6),
      );
      expect(
        last.glsl.indexOf('//!DESC AWHybrid-RestoreS-4'),
        lessThan(last.glsl.indexOf('//!DESC $expectedNvl')),
      );
      expect(last.glsl, isNot(contains('//!HOOK LUMA')));
      if (tier == CunnyPreset.performance) {
        expect(last.glsl, contains('vec3(0.299, 0.587, 0.114)'));
      }
    }
    bundle.denyNvl = true;
    final failed = await run(false, CunnyPreset.performance);
    expect(failed.unavailableReason, UpscalingPreviewUnavailable.failed);
    expect(failed.enhancedPng, isNull);
    expect(
      calls,
      hasLength(3),
    ); // No restore-only picture mislabeled as Hybrid 2×.
    expect(scratch.listSync(), isEmpty);
  }, skip: !Platform.isLinux);

  test('Apple still bridge keeps Restore at 1× and uses the installed Anime4K chain at 2×', () async {
    // Exercise the real request preparation, path selection and PNG validation
    // with an injected final FFI call; this is not physical Metal validation.
    final input = _image(45, 37);
    final calls = <({List<String> files, String hash, int? w, int? h})>[];
    final bundle = _AssetProbe();
    final installed = await makeAnime4kShaders('custom-apple');
    const names = [
      'Anime4K_Clamp_Highlights.glsl',
      'Anime4K_Restore_CNN_M.glsl',
    ];
    var bundledLookups = 0;
    final renderer = DefaultUpscalingPreviewRenderer(
      tempRoot: scratch,
      useAppleMetal: true,
      hybridAssets: HybridShaderAssets(
        bundle: bundle,
        cache: () async => models,
      ),
      bundledAnime4kDirectory: () async {
        bundledLookups++;
        throw StateError(
          'must not substitute the stock chain for a selected folder',
        );
      },
      anime4kMetalRenderer:
          (inputPath, outputPath, paths, hash, width, height) async {
            final decoded = img.decodePng(await File(inputPath).readAsBytes())!;
            expect((decoded.width, decoded.height), (45, 37));
            calls.add((files: paths, hash: hash, w: width, h: height));
            await File(outputPath).writeAsBytes(
              _image(
                width ?? decoded.width,
                height ?? decoded.height,
                offset: 7,
              ),
            );
            return true;
          },
    );
    final restored = await renderer.render(
      UpscalingPreviewRequest(
        engine: UpscalingEngine.hybrid,
        sourceImageBytes: input,
        nativeSize: true,
      ),
    );
    expect(restored.unavailableReason, isNull);
    expect((restored.width, restored.height), (45, 37));
    expect(bundle.reads, [hybridRestoreAsset]);
    expect(calls.single.files.map(p.basename), [
      p.basename(hybridRestoreAsset),
    ]);
    expect(calls.single.hash, hybridRestoreShaderSha256);
    expect((calls.single.w, calls.single.h), (null, null));
    final scaled = await renderer.render(
      UpscalingPreviewRequest(
        engine: UpscalingEngine.anime4k,
        sourceImageBytes: input,
        anime4kShaderDirectory: installed,
        installedAnime4kPipeline: const Anime4kPipeline(
          value: 'fixture-installed',
          files: names,
          missing: [],
          pipelineHash: 'fixture-digest',
        ),
      ),
    );
    expect(scaled.unavailableReason, isNull);
    expect((scaled.width, scaled.height), (90, 74));
    expect(calls.last.files, [
      for (final name in names) p.join(installed, name),
    ]);
    expect(calls.last.hash, 'fixture-digest');
    expect((calls.last.w, calls.last.h), (90, 74));
    expect(calls, hasLength(2));
    expect(bundledLookups, 0);
    expect(scratch.listSync(), isEmpty);
  });

  test('matches the original extent and rejects black, wrong-sized and fake output', () async {
    var attempt = 0;
    final shaderDirectory = await makeAnime4kShaders('bundled');
    final input = _image(640, 360);
    final control = previewLanczos3(
      previewLanczos3(img.decodePng(input)!, 256, 144), 512, 288,
    );
    final outputs = <Uint8List>[
      img.encodePng(control), // Same decoded pixels, different PNG encoding.
      _image(512, 287, offset: 7),
      img.encodePng(img.Image(width: 512, height: 288, numChannels: 3)),
      _image(512, 288, offset: 7),
    ];
    final renderer = DefaultUpscalingPreviewRenderer(
      tempRoot: scratch,
      mpvLibrary: () => 'fake-mpv',
      bundledAnime4kDirectory: () async => shaderDirectory,
      mpvRenderer:
          ({
            required libraryPath,
            required inputPath,
            required shaderChain,
            required width,
            required height,
            required requiredPasses,
          }) async {
            expect((width, height), (512, 288));
            expect(
              shaderChain,
              contains(p.join(shaderDirectory, 'Anime4K_Restore_CNN_M.glsl')),
            );
            return outputs[attempt++];
          },
    );
    final request = UpscalingPreviewRequest(
      engine: UpscalingEngine.anime4k,
      sourceImageBytes: input,
    );
    for (var i = 0; i < 3; i++) {
      final result = await renderer.render(request);
      expect(result.unavailableReason, UpscalingPreviewUnavailable.failed);
      expect(result.enhancedPng, isNull);
      expect(scratch.listSync(), isEmpty);
    }
    final result = await renderer.render(request);
    expect(result.unavailableReason, isNull);
    expect(result.enhancedPng, outputs.last);
  }, skip: !Platform.isLinux);

  test(
    'Apple still preview requires opaque RGB on the actual bundled sample',
    () async {
      final sample = await File('assets/images/anime4k_sample.jpg')
          .readAsBytes();
      final installed = await makeAnime4kShaders('preview-opaque');
      var attempts = 0;
      final renderer = DefaultUpscalingPreviewRenderer(
        tempRoot: scratch,
        useAppleMetal: true,
        anime4kMetalRenderer: (input, output, _, _, width, height) async {
          final source = img.decodePng(await File(input).readAsBytes())!;
          expect((width, height), (source.width * 2, source.height * 2));
          final pixels = img.copyResize(
            source.convert(numChannels: 4),
            width: width!,
            height: height!,
            interpolation: img.Interpolation.linear,
          );
          // Simulate a learned RGB correction with and without leaking the
          // shader's fourth arithmetic channel into PNG alpha.
          final changed = pixels.getPixel(12, 12);
          changed.g = (changed.g.toInt() + 16) & 255;
          if (attempts++ == 0) changed.a = 239;
          await File(output).writeAsBytes(img.encodePng(pixels));
          return true;
        },
      );
      final request = UpscalingPreviewRequest(
        engine: UpscalingEngine.anime4k,
        sourceImageBytes: sample,
        anime4kShaderDirectory: installed,
        installedAnime4kPipeline: const Anime4kPipeline(
          value: 'fixture-installed',
          files: ['Anime4K_Restore_CNN_M.glsl'],
          missing: [],
          pipelineHash: 'opaque-rgb',
        ),
      );

      final rejected = await renderer.render(request);
      expect(rejected.unavailableReason, UpscalingPreviewUnavailable.failed);
      expect(rejected.enhancedPng, isNull);

      final accepted = await renderer.render(request);
      expect(accepted.unavailableReason, isNull);
      final original = img.decodePng(accepted.originalPng!)!.getPixel(12, 12);
      final enhanced = img.decodePng(accepted.enhancedPng!)!.getPixel(12, 12);
      expect(enhanced.a, 255);
      expect(enhanced.g, isNot(original.g));
      expect(scratch.listSync(), isEmpty);
    },
  );

  test('a complete custom folder is used; missing folders fall back or report missing', () async {
    final custom = await makeAnime4kShaders('custom');
    final bundle = await makeAnime4kShaders('bundled');
    var bundleLookups = 0;
    final seen = <String>[];
    final renderer = DefaultUpscalingPreviewRenderer(
      tempRoot: scratch,
      mpvLibrary: () => 'fake-mpv',
      bundledAnime4kDirectory: () async {
        bundleLookups++;
        return bundle;
      },
      mpvRenderer:
          ({
            required libraryPath,
            required inputPath,
            required shaderChain,
            required width,
            required height,
            required requiredPasses,
          }) async {
            seen.add(shaderChain);
            return _image(width, height, offset: 7);
          },
    );
    Future<UpscalingPreviewResult> run() => renderer.render(
      UpscalingPreviewRequest(
        engine: UpscalingEngine.anime4k,
        sourceImageBytes: _image(32, 24),
        anime4kShaderDirectory: custom,
      ),
    );
    expect((await run()).unavailableReason, isNull);
    expect(bundleLookups, 0);
    expect(seen.single, contains(custom));
    await Directory(custom).delete(recursive: true);
    expect((await run()).unavailableReason, isNull);
    expect(bundleLookups, 1);
    expect(seen.last, contains(bundle));
    await Directory(bundle).delete(recursive: true);
    expect(
      (await run()).unavailableReason,
      UpscalingPreviewUnavailable.shadersMissing,
    );
    expect(seen, hasLength(2));
    expect(scratch.listSync(), isEmpty);
  }, skip: !Platform.isLinux);

  test(
    'stale requests never publish and are serialized through cleanup',
    () async {
      final firstInput = Completer<String>();
      final release = Completer<void>();
      var stale = false;
      var calls = 0;
      final directory = await makeAnime4kShaders('bundled');
      final renderer = DefaultUpscalingPreviewRenderer(
        tempRoot: scratch,
        mpvLibrary: () => 'fake-mpv',
        bundledAnime4kDirectory: () async => directory,
        mpvRenderer:
            ({
              required libraryPath,
              required inputPath,
              required shaderChain,
              required width,
              required height,
              required requiredPasses,
            }) async {
              calls++;
              if (calls == 1) {
                firstInput.complete(inputPath);
                await release.future;
              } else {
                expect(await File(await firstInput.future).exists(), isFalse);
              }
              return _image(width, height, offset: 7);
            },
      );
      final request = UpscalingPreviewRequest(
        engine: UpscalingEngine.anime4k,
        sourceImageBytes: _image(32, 24),
      );
      final older = renderer.render(request, isCancelled: () => stale);
      final input = await firstInput.future.timeout(const Duration(seconds: 5));
      stale = true;
      final skipped = renderer.render(request, isCancelled: () => true);
      final latest = renderer.render(request);
      expect(await File(input).exists(), isTrue);
      expect(calls, 1);
      release.complete();
      expect(
        (await older).unavailableReason,
        UpscalingPreviewUnavailable.cancelled,
      );
      expect(
        (await skipped).unavailableReason,
        UpscalingPreviewUnavailable.cancelled,
      );
      expect((await latest).unavailableReason, isNull);
      expect(calls, 2);
      expect(scratch.listSync(), isEmpty);
    },
    skip: !Platform.isLinux,
  );

  // On Mesa, MESA_SHADER_CACHE_DISABLE=true also exercises cold compilation.
  // The highest NVL tier can finish its first draw after the polling deadline;
  // the preview must still complete the already-proven held-frame readback.
  final realMpv = Platform.environment['ANIMEWITCHER_TEST_PREVIEW_MPV'];
  test('real EGL readback: standalone, classic and both Hybrid layouts admit a real adaptive pass', () async {
    final asset = await rootBundle.load('assets/images/anime4k_sample.jpg');
    final bytes = asset.buffer.asUint8List(asset.offsetInBytes, asset.lengthInBytes);
    final archive = await rootBundle.load('assets/anime4k-preview/Anime4K_v4.0.zip');
    final pack = await Anime4kDownloader.installVerifiedArchive(
      archive.buffer.asUint8List(archive.offsetInBytes,archive.lengthInBytes),
      target:Directory(p.join(root.path,'shader-pack')),
    );
    final renderer = DefaultUpscalingPreviewRenderer(
      tempRoot: scratch, hybridAssets: HybridShaderAssets(cache: () async => models),
      mpvLibrary: () => realMpv!, bundledAnime4kDirectory: () async => pack.directory,
    );
    for (final (engine,native) in [(UpscalingEngine.off,true),(UpscalingEngine.anime4k,false),
      (UpscalingEngine.hybrid,true),(UpscalingEngine.hybrid,false)]) {
      final result = await renderer.render(UpscalingPreviewRequest(
        engine:engine, sourceImageBytes:bytes, nativeSize:native, anime4kMode:Anime4kMode.a,
        anime4kQuality:Anime4kQuality.s, adaptiveLines:AdaptiveLines.veryStrong));
      expect(result.unavailableReason, isNull, reason:'$engine native=$native');
      expect(result.originalPng,isNot(equals(result.enhancedPng)));
    }
  }, skip: realMpv == null || !Platform.isLinux, timeout: const Timeout(Duration(minutes:2)));

  test('private Y4M preview round trips BT.601 full-range color without a guessed matrix', () async {
    const colors = [
      [212, 41, 28],
      [24, 164, 42],
      [58, 46, 201],
      [24, 24, 24],
      [220, 220, 220],
    ];
    final source = img.Image(width: 50, height: 20, numChannels: 3);
    for (final pixel in source) {
      final rgb = colors[pixel.x ~/ 10];
      pixel.setRgb(rgb[0], rgb[1], rgb[2]);
    }
    final identity = File(p.join(root.path, 'preview-color-control.glsl'));
    await identity.writeAsString(
      '//!DESC PreviewColorControl\n//!HOOK MAIN\n//!BIND HOOKED\nvec4 hook() { return HOOKED_tex(HOOKED_pos); }\n',
    );
    Uint8List? measured;
    final renderer = DefaultUpscalingPreviewRenderer(
      tempRoot: scratch,
      hybridAssets: HybridShaderAssets(cache: () async => models),
      mpvLibrary: () => realMpv!,
      mpvRenderer:
          ({
            required libraryPath,
            required inputPath,
            required shaderChain,
            required width,
            required height,
            required requiredPasses,
          }) async {
            measured = await renderUpscalingMpvPreview(
              libraryPath: libraryPath,
              inputPath: inputPath,
              shaderChain: identity.path,
              width: width,
              height: height,
              requiredPasses: const {'PreviewColorControl'},
            );
            return null;
          },
    );
    await renderer.render(
      UpscalingPreviewRequest(
        engine: UpscalingEngine.hybrid,
        nativeSize: true,
        sourceImageBytes: img.encodePng(source),
      ),
    );
    expect(measured, isNotNull);
    final decoded = img.decodePng(measured!)!;
    for (var i = 0; i < colors.length; i++) {
      final c = decoded.getPixel(i * 10 + 5, 10);
      for (final (actual, expected) in [
        (c.r, colors[i][0]),
        (c.g, colors[i][1]),
        (c.b, colors[i][2]),
      ]) {
        expect(
          (actual - expected).abs(),
          lessThanOrEqualTo(2),
          reason: 'swatch $i',
        );
      }
    }
  }, skip: realMpv == null || !Platform.isLinux);
  test(
    'real EGL readback: Anime4K, 1× Restore, and all five Hybrid 2× tiers',
    () async {
      final asset = await rootBundle.load('assets/images/anime4k_sample.jpg');
      final input = asset.buffer.asUint8List(
        asset.offsetInBytes,
        asset.lengthInBytes,
      );
      final pack = await rootBundle.load(
        'assets/anime4k-preview/Anime4K_v4.0.zip',
      );
      final anime = await Anime4kDownloader.installVerifiedArchive(
        pack.buffer.asUint8List(pack.offsetInBytes, pack.lengthInBytes),
        target: Directory(p.join(root.path, 'anime4k')),
      );
      final renderer = DefaultUpscalingPreviewRenderer(
        tempRoot: scratch,
        mpvLibrary: () => realMpv!,
        hybridAssets: HybridShaderAssets(cache: () async => models),
        bundledAnime4kDirectory: () async => anime.directory,
      );
      final cases = [
        (UpscalingEngine.anime4k, false, CunnyPreset.hybridDefault),
        (UpscalingEngine.hybrid, true, CunnyPreset.hybridDefault),
        for (final preset in CunnyPreset.values)
          (UpscalingEngine.hybrid, false, preset),
      ];
      final hashes = <int>{};
      for (final (engine, native, preset) in cases) {
        final result = await renderer.render(
          UpscalingPreviewRequest(
            engine: engine,
            sourceImageBytes: input,
            anime4kMode: Anime4kMode.a,
            anime4kQuality: Anime4kQuality.s,
            cunnyPreset: preset,
            nativeSize: native,
          ),
        );
        expect(
          result.unavailableReason,
          isNull,
          reason: '$engine preset=$preset native=$native',
        );
        final side = native ? 256 : 512;
        expect((result.width, result.height), (side, side));
        expect(hashes.add(Object.hashAll(result.enhancedPng!)), isTrue);
        final original = img.decodePng(result.originalPng!)!;
        final source = img.copyResize(
          img.decodeJpg(input)!,
          width: side,
          height: side,
        );
        double distance(img.Image compared, bool flipped) {
          var total = 0.0;
          for (var y = 0; y < side; y += 16) {
            for (var x = 0; x < side; x += 16) {
              total +=
                  (compared.getPixel(x, y).luminance -
                          source
                              .getPixel(x, flipped ? side - 1 - y : y)
                              .luminance)
                      .abs();
            }
          }
          return total;
        }

        final enhanced = img.decodePng(result.enhancedPng!)!;
        for (final preview in [original, enhanced]) {
          expect(
            distance(preview, false),
            lessThan(distance(preview, true) / 2),
            reason: '$engine native=$native: sample top row must remain top',
          );
        }

        expect(scratch.listSync(), isEmpty);
      }
    },
    skip: realMpv == null || !Platform.isLinux,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

Uint8List _image(int width, int height, {int offset = 0}) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  for (final pixel in image) {
    pixel.setRgb(
      (pixel.x * 17 + offset) % 256,
      (pixel.y * 19) % 256,
      ((pixel.x + pixel.y) * 11) % 256,
    );
  }
  return img.encodePng(image, level: 2);
}

// Record production asset reads without replacing the shader bytes.
final class _AssetProbe extends CachingAssetBundle {
  final reads = <String>[];
  bool denyNvl = false;

  @override
  Future<ByteData> load(String key) async {
    reads.add(key);
    if (denyNvl && key.contains('/nvl/')) throw StateError('missing NVL');
    return rootBundle.load(key);
  }
}
