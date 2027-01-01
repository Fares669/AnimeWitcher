import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/features/player/data/anime4k_shader_library.dart';
import 'package:animewitcher/features/player/data/preview_lanczos.dart';
import 'package:animewitcher/features/player/data/upscaling_preferences.dart';
import 'package:animewitcher/features/player/data/upscaling_preview_renderer.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

const _stock = bool.fromEnvironment('CYCLE60_LANCZOS_OUTPUT_STOCK');

String _sha(List<int> bytes) => sha256.convert(bytes).toString();
String _rgb(img.Image image) => _sha(image.getBytes(order: img.ChannelOrder.rgb));
String _rgba(img.Image image) => _sha(image.getBytes(order: img.ChannelOrder.rgba));

// Actual work witness enabled only by the temporary paired CI probe.
List<int>? _work() => null;

void _checkDirectWork(List<int>? before, int bytes, String phase) {
  final after = _work();
  if (before == null || after == null) return;
  final work = [after[0] - before[0], after[1] - before[1]];
  expect(work, _stock && bytes > 0 ? [1, bytes] : [0, 0], reason: phase);
  // ignore: avoid_print
  print('C60_LANCZOS_COPY stock=$_stock phase=$phase copies=${work[0]} '
      'bytes=${work[1]}');
}

img.Image _source(int channels) {
  final image = img.Image(
    width: 19, height: 11, numChannels: channels,
    textData: {'sample': 'source metadata'},
    backgroundColor: img.ColorRgb8(1, 2, 3),
    loopCount: 7, frameDuration: 33, frameIndex: 4,
    frameType: img.FrameType.animation,
  );
  image.exif.imageIfd.imageDescription = 'rotated metadata remains on source';
  image.exif.imageIfd.orientation = 6;
  image.setExtraChannel('fixture', img.ImageDataUint8(19, 11, 1));
  for (final px in image) {
    final r = (17 * px.x + 13 * px.y + 5) % 256;
    final g = (31 * px.x + 19 * px.y + 7) % 256;
    final b = (7 * px.x + 41 * px.y + px.x * px.y) % 256;
    if (channels == 4) {
      px.setRgba(r, g, b, (53 * px.x + 17 * px.y + 11) % 256);
    } else {
      px.setRgb(r, g, b);
    }
  }
  return image;
}

// Separate full-frame oracle for the expected already-resized still,
// not a call to the renderer's private YUV function.
Uint8List _expectedYuvFrame(img.Image image) {
  final pixels = image.width * image.height;
  final bytes = Uint8List(6 + pixels * 3)
    ..setAll(0, ascii.encode('FRAME\n'));
  var i = 6;
  for (final px in image) {
    final r = px.r, g = px.g, b = px.b;
    bytes[i] = (0.299 * r + 0.587 * g + 0.114 * b).round().clamp(0, 255);
    bytes[i + pixels] = (128 - 0.168736 * r - 0.331264 * g + 0.5 * b)
        .round().clamp(0, 255);
    bytes[i + pixels * 2] = (128 + 0.5 * r - 0.418688 * g - 0.081312 * b)
        .round().clamp(0, 255);
    i++;
  }
  expect(i, pixels + 6);
  return bytes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('resampled RGB is independent and exact for both convolution orders', () {
    for (final channels in [3, 4]) {
      final source = _source(channels);
      final original = _sha(source.toUint8List());
      final beforeIdentity = _work();
      final identity = previewLanczos3(source, 19, 11);
      expect(identity, same(source));
      expect(identity.data, same(source.data));
      expect(identity.numChannels, channels);
      expect(identity.exif.imageIfd.orientation, 6);
      expect(identity.textData, {'sample': 'source metadata'});
      expect(identity.frameIndex, 4);
      expect(_sha(identity.toUint8List()), original);
      _checkDirectWork(beforeIdentity, 0, 'identity-$channels');
      // ignore: avoid_print
      print('C60_LANCZOS_PIXELS phase=identity-$channels raw=$original '
          'width=19 height=11 channels=$channels');

      // Both axes, up/down/mixed, asymmetric extents, positive one-pixel
      // output and a single unchanged axis.
      for (final (w, h) in [
        (37, 5), (7, 23), (38, 22), (11, 19), (1, 1), (19, 1), (1, 11),
      ]) {
        final phase = '$channels-${w}x$h';
        final before = _work();
        final result = previewLanczos3(source, w, h);
        _checkDirectWork(before, w * h * 3, phase);
        expect(result, isNot(same(source)));
        expect(result.data, isA<img.ImageDataUint8>());
        expect(result.data, isNot(same(source.data)));
        final resultData = result.data! as img.ImageDataUint8;
        final sourceData = source.data! as img.ImageDataUint8;
        expect(resultData.data, isNot(same(sourceData.data)));
        expect(resultData.data.lengthInBytes, w * h * 3);
        expect((result.width, result.height, result.rowStride), (w, h, w * 3));
        expect(result.format, img.Format.uint8);
        expect(result.numChannels, 3);
        expect(result.hasPalette, isFalse);
        expect(result.hasExif, isFalse);
        expect(result.iccProfile, isNull);
        expect(result.textData, isNull);
        expect(result.extraChannels, isNull);
        expect(result.backgroundColor, isNull);
        expect(result.frameType, img.FrameType.sequence);
        expect((result.loopCount, result.frameDuration, result.frameIndex),
            (0, 0, 0));
        expect(result.frames.single, same(result));
        expect(result.lengthInBytes, w * h * 3);
        expect(result.every((px) => px.a == 255), isTrue);
        final rgbSha = _rgb(result);
        final rgbaSha = _rgba(result);
        final png = img.encodePng(result, level: 2);
        final decoded = img.decodePng(png)!;
        expect((decoded.width, decoded.height), (w, h));
        expect(_rgb(decoded), rgbSha);
        expect(_rgba(decoded), rgbaSha);
        // ignore: avoid_print
        print('C60_LANCZOS_PIXELS phase=$phase '
            'vertical_first=${19 * h <= w * 11} '
            'rgb=$rgbSha rgba=$rgbaSha png=${_sha(png)}');
        expect(_sha(source.toUint8List()), original);

        // Neither output mutation nor a later source mutation leaks across.
        final outputR = resultData.data[0];
        resultData.data[0] = (outputR + 1) & 255;
        expect(_sha(source.toUint8List()), original);
        final changed = _sha(resultData.data);
        expect(changed, isNot(rgbSha));
        final sourceR = sourceData.data[0];
        sourceData.data[0] = (sourceR + 1) & 255;
        expect(_sha(resultData.data), changed);
        sourceData.data[0] = sourceR;
        expect(_sha(source.toUint8List()), original);
        expect(source.exif.imageIfd.orientation, 6);
        expect(source.textData, {'sample': 'source metadata'});
      }
    }
  });

  test('actual bundled 1x and 2x preparations preserve Apple PNG and MPV YUV',
      () async {
    final root = await Directory.systemTemp.createTemp('c60-preview-lanczos-');
    addTearDown(() async { await root.delete(recursive: true); });
    final scratch = await Directory(p.join(root.path, 'scratch')).create();
    final shader = File(p.join(root.path, 'Anime4K_Restore_CNN_M.glsl'));
    await shader.writeAsString('// private deterministic fixture shader');
    final pipeline = Anime4kPipeline(
      value: shader.path, files: [p.basename(shader.path)],
      missing: const [], pipelineHash: 'c60-fixture-installed',
      sourcePaths: [shader.path],
    );

    final sample = await File('assets/images/anime4k_sample.jpg').readAsBytes();
    final sampleSha = _sha(sample);
    final decoded = img.decodeJpg(sample)!;
    expect((decoded.width, decoded.height, decoded.numChannels), (500, 500, 3));
    final low = previewLanczos3(img.bakeOrientation(decoded), 256, 256);
    final pngInput = img.encodePng(low, level: 2);
    final yuvFrame = _expectedYuvFrame(low);
    final frameSha = _sha(yuvFrame);
    final yuvHeader = ascii.encode(
      'YUV4MPEG2 W256 H256 F24:1 Ip A1:1 C444 XCOLORRANGE=FULL\n',
    );
    expect(yuvFrame.length, 6 + 256 * 256 * 3);

    for (final scale in [1, 2]) {
      final side = 256 * scale;
      final reference = scale == 1
          ? low
          : previewLanczos3(low, side, side);
      final original = img.encodePng(reference, level: 2);
      final corrected = img.Image.from(reference);
      final px = corrected.getPixel(3, 5);
      px.r = (px.r.toInt() + 13) & 255;
      final enhanced = img.encodePng(corrected, level: 2);
      expect(_rgb(corrected), isNot(_rgb(reference)));

      for (final apple in [true, false]) {
        final phase = '${apple ? 'apple' : 'mpv'}-$scale';
        final work = <List<int>>[];
        final prepared = <int>[];
        final inputHashes = <String>[];
        var sinkCalls = 0;
        final renderer = DefaultUpscalingPreviewRenderer(
          useAppleMetal: apple,
          tempRoot: scratch,
          mpvLibrary: () => 'fake-mpv',
          bundledAnime4kDirectory: () async =>
              throw StateError('must retain the installed fixture chain'),
          debugOnPreparedInputBytes: prepared.add,
          // C60_PREPARED_COPY_OBSERVER
          anime4kMetalRenderer:
              (input, output, paths, hash, width, height) async {
            expect(apple, isTrue);
            sinkCalls++;
            expect((width, height), scale == 1 ? (null, null) : (side, side));
            expect(paths, [shader.path]);
            expect(hash, 'c60-fixture-installed');
            final bytes = await File(input).readAsBytes();
            expect(bytes, orderedEquals(pngInput));
            final still = img.decodePng(bytes)!;
            expect((still.width, still.height), (256, 256));
            expect(_rgb(still), _rgb(low));
            expect(_rgba(still), _rgba(low));
            inputHashes.add(_sha(bytes));
            await File(output).writeAsBytes(enhanced);
            return true;
          },
          mpvRenderer: ({
            required libraryPath,
            required inputPath,
            required shaderChain,
            required width,
            required height,
            required requiredPasses,
          }) async {
            expect(apple, isFalse);
            sinkCalls++;
            expect(libraryPath, 'fake-mpv');
            expect(shaderChain, shader.path);
            expect(requiredPasses, isEmpty);
            expect((width, height), (side, side));
            final bytes = await File(inputPath).readAsBytes();
            expect(bytes.length, yuvHeader.length + 5 * yuvFrame.length);
            expect(bytes.take(yuvHeader.length), orderedEquals(yuvHeader));
            for (var i = 0; i < 5; i++) {
              final start = yuvHeader.length + i * yuvFrame.length;
              final actual = Uint8List.sublistView(
                bytes, start, start + yuvFrame.length,
              );
              expect(_sha(actual), frameSha, reason: 'actual frame $i');
            }
            inputHashes.add(_sha(bytes));
            return enhanced;
          },
        );
        final result = await renderer.render(
          UpscalingPreviewRequest(
            engine: UpscalingEngine.anime4k,
            sourceImageBytes: sample,
            anime4kShaderDirectory: root.path,
            installedAnime4kPipeline: pipeline,
            nativeSize: scale == 1,
          ),
        );
        expect(result.unavailableReason, isNull, reason: phase);
        expect((result.width, result.height), (side, side));
        expect(sinkCalls, 1);
        expect(inputHashes, hasLength(1));
        expect(prepared, [
          apple ? pngInput.length : yuvHeader.length + yuvFrame.length,
        ]);
        expect(result.originalPng, orderedEquals(original));
        expect(result.enhancedPng, orderedEquals(enhanced));
        final actualOriginal = img.decodePng(result.originalPng!)!;
        final actualEnhanced = img.decodePng(result.enhancedPng!)!;
        expect(_rgb(actualOriginal), _rgb(reference));
        expect(_rgba(actualOriginal), _rgba(reference));
        expect(_rgb(actualEnhanced), _rgb(corrected));
        expect(_rgba(actualEnhanced), _rgba(corrected));
        expect(_sha(sample), sampleSha);
        expect(scratch.listSync(), isEmpty);

        if (_work() != null) {
          final expectedBytes = 256 * 256 * 3 +
              (scale == 2 ? 512 * 512 * 3 : 0);
          expect(work, [
            _stock ? [scale, expectedBytes] : [0, 0],
          ], reason: phase);
          // ignore: avoid_print
          print('C60_PREVIEW_COPY stock=$_stock phase=$phase '
              'copies=${work.single[0]} bytes=${work.single[1]}');
        } else {
          expect(work, isEmpty);
        }
        // ignore: avoid_print
        print('C60_PREVIEW_PIXELS phase=$phase sample=$sampleSha '
            'input=${inputHashes.single} prepared_bytes=${prepared.single} '
            'low_rgb=${_rgb(low)} yuv_frame=$frameSha '
            'original=${_sha(result.originalPng!)} '
            'original_rgb=${_rgb(actualOriginal)} '
            'original_rgba=${_rgba(actualOriginal)} '
            'enhanced=${_sha(result.enhancedPng!)} '
            'enhanced_rgb=${_rgb(actualEnhanced)} '
            'enhanced_rgba=${_rgba(actualEnhanced)}');
      }
    }
  }, skip: !Platform.isLinux);
}
