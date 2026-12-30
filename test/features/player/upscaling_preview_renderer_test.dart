import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/data/adaptive_line_source.dart';
import 'package:animewitcher/features/player/data/anime4k_download.dart';
import 'package:animewitcher/features/player/data/anime4k_shader_library.dart';
import 'package:animewitcher/features/player/data/preview_lanczos.dart';
import 'package:animewitcher/features/player/data/upscaling_preview_mpv.dart';
import 'package:animewitcher/features/player/data/upscaling_preferences.dart';
import 'package:animewitcher/features/player/data/upscaling_preview_renderer.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory scratch;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('preview-renderer-test-');
    scratch = await Directory(p.join(root.path, 'scratch')).create();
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
    final source = _image(45, 37);
    for (final apple in [false, true]) {
      var calls = 0;
      final r = DefaultUpscalingPreviewRenderer(
        useAppleMetal: apple,
        tempRoot: scratch,
        mpvLibrary: () => 'fake-mpv',
        bundledAnime4kDirectory: () async =>
            throw StateError('loaded upstream CNN for standalone'),
        anime4kMetalRenderer:
            (input, output, paths, hash, width, height) async {
              calls++;
              expect(paths.length, 1);
              expect(
                await File(paths.single).readAsString(),
                adaptiveLineShader(AdaptiveLines.medium),
              );
              expect((width, height), (null, null));
              await File(output).writeAsBytes(_image(45, 37, offset: 7));
              return true;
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
              calls++;
              expect(requiredPasses, {adaptiveLinePassName});
              expect(
                await File(shaderChain).readAsString(),
                adaptiveLineShader(AdaptiveLines.medium),
              );
              expect((width, height), (45, 37));
              return _image(width, height, offset: 7);
            },
      );
      final result = await r.render(
        UpscalingPreviewRequest(
          engine: UpscalingEngine.off,
          sourceImageBytes: source,
          adaptiveLines: AdaptiveLines.medium,
        ),
      );
      expect(result.unavailableReason, isNull);
      expect((result.width, result.height), (45, 37));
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
          engine: UpscalingEngine.anime4k,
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
              engine: UpscalingEngine.anime4k,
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

  test('Apple still bridge uses the native-size adaptive pass or the installed Anime4K chain at 2×', () async {
    // Exercise the real request preparation, path selection and PNG validation
    // with an injected final FFI call; this is not physical Metal validation.
    final input = _image(45, 37);
    final calls = <({List<String> files, String hash, int? w, int? h})>[];
    final installed = await makeAnime4kShaders('custom-apple');
    const names = [
      'Anime4K_Clamp_Highlights.glsl',
      'Anime4K_Restore_CNN_M.glsl',
    ];
    final paths = [
      p.join(installed, names.first),
      p.join(root.path, 'guarded', names.last),
    ];
    var bundledLookups = 0;
    final renderer = DefaultUpscalingPreviewRenderer(
      tempRoot: scratch,
      useAppleMetal: true,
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
            if (width == null && height == null) {
              expect(paths, hasLength(1));
              expect(
                await File(paths.single).readAsString(),
                adaptiveLineShader(AdaptiveLines.medium),
              );
            }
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
        engine: UpscalingEngine.off,
        sourceImageBytes: input,
        adaptiveLines: AdaptiveLines.medium,
        nativeSize: true,
      ),
    );
    expect(restored.unavailableReason, isNull);
    expect((restored.width, restored.height), (45, 37));
    expect((calls.single.w, calls.single.h), (null, null));
    final scaled = await renderer.render(
      UpscalingPreviewRequest(
        engine: UpscalingEngine.anime4k,
        sourceImageBytes: input,
        anime4kShaderDirectory: installed,
        installedAnime4kPipeline: Anime4kPipeline(
          value: 'fixture-installed',
          files: names,
          missing: [],
          pipelineHash: 'fixture-digest',
          sourcePaths: paths,
        ),
      ),
    );
    expect(scaled.unavailableReason, isNull);
    expect((scaled.width, scaled.height), (90, 74));
    // A cached derivative keeps the original filename for presentation. The
    // Apple preview must send its actual path, not recreate it from that name.
    expect(calls.last.files, paths);
    expect(calls.last.hash, 'fixture-digest');
    expect((calls.last.w, calls.last.h), (90, 74));
    expect(calls, hasLength(2));
    expect(bundledLookups, 0);
    expect(
      scratch.listSync().map((entry) => p.basename(entry.path)),
      ['aw_adaptive_lines'],
    );
  });

  test(
    'still preview retains one YUV frame and writes all warmup frames byte for byte',
    () async {
      final directory = await makeAnime4kShaders('preview-yuv-buffers');
      final preparedBytes = <int>[];
      final fileHashes = <String>[];
      final fileLengths = <int>[];
      var failAfterInput = false;
      const headerText =
          'YUV4MPEG2 W256 H256 F24:1 Ip A1:1 C444 XCOLORRANGE=FULL\n';
      final header = ascii.encode(headerText);
      const frameBytes = 6 + 256 * 256 * 3;
      final outputBytes = header.length + 5 * frameBytes;
      final oneFrameBytes = header.length + frameBytes;
      // Golden computed from the synthetic RGB fixture's complete full-range
      // BT.601 YUV444 raster and five identical frame records.
      const expectedHash =
          'dd560985575a44d01fdb5bb5161042394f389967e43689c39aa566cf22bda4ff';
      final renderer = DefaultUpscalingPreviewRenderer(
        useAppleMetal: false,
        tempRoot: scratch,
        mpvLibrary: () => 'fake-mpv',
        bundledAnime4kDirectory: () async => directory,
        debugOnPreparedInputBytes: preparedBytes.add,
        mpvRenderer: ({
          required libraryPath,
          required inputPath,
          required shaderChain,
          required width,
          required height,
          required requiredPasses,
        }) async {
          expect((width, height), (512, 512));
          final data = await File(inputPath).readAsBytes();
          expect(data, hasLength(outputBytes));
          expect(data.take(header.length), orderedEquals(header));
          for (var n = 0; n < 5; n++) {
            final start = header.length + n * frameBytes;
            expect(ascii.decode(data.sublist(start, start + 6)), 'FRAME\n');
          }
          final hash = sha256.convert(data).toString();
          expect(hash, expectedHash);
          fileHashes.add(hash);
          fileLengths.add(data.length);
          if (failAfterInput) throw StateError('fixture render failure');
          return _image(width, height, offset: 7);
        },
      );
      final request = UpscalingPreviewRequest(
        engine: UpscalingEngine.anime4k,
        sourceImageBytes: _image(256, 256),
      );
      final accepted = await renderer.render(request);
      expect(accepted.unavailableReason, isNull);
      expect((accepted.width, accepted.height), (512, 512));
      expect(scratch.listSync(), isEmpty);
      failAfterInput = true;
      expect((await renderer.render(request)).unavailableReason,
          UpscalingPreviewUnavailable.failed);
      expect(scratch.listSync(), isEmpty);
      expect(fileHashes, List.filled(2, expectedHash));
      expect(fileLengths, List.filled(2, outputBytes));
      final expectedPayload =
          const bool.fromEnvironment('CYCLE16_YUV_PAYLOAD_BASELINE')
          ? outputBytes
          : oneFrameBytes;
      // ignore: avoid_print
      print('preview_yuv prepared_bytes=$preparedBytes '
          'file_bytes=$fileLengths sha256=${fileHashes.first}');
      expect(preparedBytes, List.filled(2, expectedPayload));
    },
    skip: !Platform.isLinux,
  );

  test('matches the original extent and rejects black, wrong-sized and fake output', () async {
    var attempt = 0;
    final shaderDirectory = await makeAnime4kShaders('bundled');
    final input = _image(640, 360);
    final control = previewLanczos3(
      previewLanczos3(img.decodePng(input)!, 256, 144),
      512,
      288,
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
      expect((accepted.width, accepted.height), (512, 512));
      expect(attempts, 2);
      final originalImage = img.decodePng(accepted.originalPng!)!;
      final enhancedImage = img.decodePng(accepted.enhancedPng!)!;
      expect((originalImage.width, originalImage.height), (512, 512));
      expect((enhancedImage.width, enhancedImage.height), (512, 512));
      final original = originalImage.getPixel(12, 12);
      final enhanced = enhancedImage.getPixel(12, 12);
      expect(enhanced.a, 255);
      expect(enhanced.g, isNot(original.g));
      // ignore: avoid_print
      print('C35_PREVIEW_VERIFY_OUTPUT '
          'original=${sha256.convert(accepted.originalPng!)} '
          'enhanced=${sha256.convert(accepted.enhancedPng!)} '
          'original_rgba=${sha256.convert(originalImage.getBytes(order: img.ChannelOrder.rgba))} '
          'enhanced_rgba=${sha256.convert(enhancedImage.getBytes(order: img.ChannelOrder.rgba))}');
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
  final realMpv = Platform.environment['ANIMEWITCHER_TEST_PREVIEW_MPV'];
  test(
    'real EGL readback: standalone and Anime4K admit a real adaptive pass',
    () async {
      final asset = await rootBundle.load('assets/images/anime4k_sample.jpg');
      final bytes = asset.buffer.asUint8List(
        asset.offsetInBytes,
        asset.lengthInBytes,
      );
      final archive = await rootBundle.load(
        'assets/anime4k-preview/Anime4K_v4.0.zip',
      );
      final pack = await Anime4kDownloader.installVerifiedArchive(
        archive.buffer.asUint8List(
          archive.offsetInBytes,
          archive.lengthInBytes,
        ),
        target: Directory(p.join(root.path, 'shader-pack')),
      );
      final renderer = DefaultUpscalingPreviewRenderer(
        tempRoot: scratch,
        mpvLibrary: () => realMpv!,
        bundledAnime4kDirectory: () async => pack.directory,
      );
      for (final (engine, native) in [
        (UpscalingEngine.off, true),
        (UpscalingEngine.anime4k, false),
      ]) {
        final result = await renderer.render(
          UpscalingPreviewRequest(
            engine: engine,
            sourceImageBytes: bytes,
            nativeSize: native,
            anime4kMode: Anime4kMode.a,
            anime4kQuality: Anime4kQuality.s,
            adaptiveLines: AdaptiveLines.veryStrong,
          ),
        );
        expect(
          result.unavailableReason,
          isNull,
          reason: '$engine native=$native',
        );
        expect(result.originalPng, isNot(equals(result.enhancedPng)));
      }
    },
    skip: realMpv == null || !Platform.isLinux,
    timeout: const Timeout(Duration(minutes: 2)),
  );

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
        engine: UpscalingEngine.off,
        adaptiveLines: AdaptiveLines.light,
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
    'real EGL readback: Anime4K preserves the bundled preview orientation',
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
        bundledAnime4kDirectory: () async => anime.directory,
      );
      for (final quality in [Anime4kQuality.s, Anime4kQuality.m]) {
        final result = await renderer.render(
          UpscalingPreviewRequest(
            engine: UpscalingEngine.anime4k,
            sourceImageBytes: input,
            anime4kMode: Anime4kMode.a,
            anime4kQuality: quality,
          ),
        );
        expect(result.unavailableReason, isNull, reason: 'quality=$quality');
        const side = 512;
        expect((result.width, result.height), (side, side));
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
            reason: 'quality=$quality: sample top row must remain top',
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
